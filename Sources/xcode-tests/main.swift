import ArgumentParser
import Foundation
import XcodeTestsCore

// MARK: Output

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

/// A plain table: no colour, no symbols, the same bytes for the same input.
func printTable(_ header: [String], _ rows: [[String]], empty: String) {
    guard !rows.isEmpty else { print(empty); return }
    let all = [header] + rows
    let widths = header.indices.map { column in all.map { $0[column].count }.max() ?? 0 }
    for row in all {
        let cells = row.enumerated().map { index, cell in
            index == row.count - 1 ? cell : cell.padding(toLength: widths[index], withPad: " ", startingAt: 0)
        }
        print(cells.joined(separator: "  "))
    }
}

func oneLine(_ text: String) -> String {
    text.replacingOccurrences(of: "\n", with: " ")
}

func percent(_ value: Double) -> String {
    String(format: "%.2f%%", value)
}

func warn(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func plural(_ count: Int, _ word: String) -> String {
    "\(count) \(word)\(count == 1 ? "" : "s")"
}

// MARK: Shared arguments

struct ScanOptions: ParsableArguments {
    @Argument(help: "The folder that holds the project, or one .xcodeproj or .xcworkspace. Default: the current folder.")
    var path: String?

    @Option(name: .long, help: "A folder name, or a path from the scanned folder, to skip. Can be given more than once.")
    var exclude: [String] = []

    @Flag(name: .long, help: "Also read Pods, Carthage, .build, DerivedData and node_modules.")
    var includeDependencies = false

    @Flag(name: .long, help: "Print JSON.")
    var json = false

    /// - Parameter complain: say on the error output which files could not be read.
    func project(complain: Bool = true) throws -> TestProject {
        let project = try TestProject(path: path, exclude: exclude, includeDependencies: includeDependencies)
        if complain {
            for (file, reason) in project.unreadable { warn("warning: \(file) was left out: \(reason)") }
        }
        return project
    }
}

struct SourceOptions: ParsableArguments {
    @Option(name: .long, help: "The scheme to change, by name or file. Only for a scheme that uses no test plan.")
    var scheme: String?

    @Option(name: .long, help: "The test plan to change, by name or file.")
    var plan: String?

    @Flag(name: .long, help: "Change every test plan, and every scheme that uses no test plan.")
    var all = false

    @Flag(name: .long, help: "Say what would change and write nothing.")
    var dryRun = false
}

struct EditReport: Encodable {
    let changes: [Change]
    let dryRun: Bool
    /// The files that were written.
    let saved: [String]
}

func finish(_ changes: [Change], _ sources: [TestSource], dryRun: Bool, json: Bool) throws {
    var saved: [String] = []
    if !dryRun {
        for source in sources where source.isChanged {
            try source.save()
            saved.append(source.file)
        }
    }
    if json { return try printJSON(EditReport(changes: changes, dryRun: dryRun, saved: saved)) }
    printTable(["KIND", "SOURCE", "ITEM", "FROM", "TO", "CHANGED"],
               changes.map { [$0.kind, $0.source, $0.item, $0.from, $0.to, $0.changed ? "yes" : "no"] }, empty: "")
    if !saved.isEmpty {
        for file in saved { print("Saved \(file)") }
    } else {
        print(changes.contains { $0.changed } ? "Dry run: nothing written" : "Nothing to change")
    }
}

// MARK: Reading the project

struct SchemeRow: Encodable {
    let name: String
    let file: String
    let shared: Bool
    let container: String
    /// The test plans the scheme names. Empty: the scheme itself says which tests run.
    let plans: [String]
    let missingPlans: [String]
    let targets: [String]
    /// The scheme's own setting; null when test plans decide.
    let coverage: CoverageSetting?

    enum CodingKeys: String, CodingKey { case name, file, shared, container, plans, missingPlans, targets, coverage }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(file, forKey: .file)
        try container.encode(shared, forKey: .shared)
        try container.encode(self.container, forKey: .container)
        try container.encode(plans, forKey: .plans)
        try container.encode(missingPlans, forKey: .missingPlans)
        try container.encode(targets, forKey: .targets)
        try container.encode(coverage, forKey: .coverage)
    }
}

struct Schemes: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "schemes",
        abstract: "Every scheme: whether it is shared, and where its tests come from."
    )

    @OptionGroup var options: ScanOptions

    func run() throws {
        let project = try options.project()
        let rows = project.schemes.map { scheme -> SchemeRow in
            let plans = project.plans(of: scheme)
            let ownTests = scheme.planReferences.isEmpty
            return SchemeRow(name: scheme.name, file: scheme.file, shared: scheme.shared, container: scheme.container,
                             plans: plans.map(\.name), missingPlans: project.missingPlans(of: scheme),
                             targets: ownTests ? scheme.targets.map(\.name) : Array(Set(plans.flatMap { $0.targets.map(\.name) })).sorted(),
                             coverage: ownTests && scheme.hasTestAction ? scheme.coverage : nil)
        }
        if options.json { return try printJSON(rows) }
        printTable(["NAME", "SHARED", "CONTAINER", "TESTS FROM", "TARGETS", "COVERAGE"], rows.map { row in
            let from = row.plans.isEmpty && row.missingPlans.isEmpty
                ? "scheme"
                : "plan: " + (row.plans + row.missingPlans.map { $0 + " (missing)" }).joined(separator: ", ")
            return [row.name, row.shared ? "yes" : "no", row.container, from, String(row.targets.count), row.coverage?.text ?? "in plan"]
        }, empty: "No schemes")
    }
}

struct PlanRow: Encodable {
    let name: String
    let file: String
    let usedBy: [String]
    let targets: [String]
    let configurations: [String]
    let coverage: CoverageSetting
    /// False when the file does not say, and the default (on) applies.
    let coverageStated: Bool
    let coverageOverrides: [String: String]
}

struct Plans: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "plans",
        abstract: "Every test plan: which schemes use it, its targets and configurations."
    )

    @OptionGroup var options: ScanOptions

    func run() throws {
        let project = try options.project()
        let rows = project.plans.map { plan in
            PlanRow(name: plan.name, file: plan.file, usedBy: project.schemes(using: plan).map(\.name), targets: plan.targets.map(\.name),
                    configurations: plan.configurations, coverage: plan.coverage, coverageStated: plan.coverageIsStated,
                    coverageOverrides: plan.coverageOverrides)
        }
        if options.json { return try printJSON(rows) }
        printTable(["NAME", "FILE", "USED BY", "TARGETS", "CONFIGURATIONS", "COVERAGE"], rows.map {
            [$0.name, $0.file, $0.usedBy.isEmpty ? "(no scheme)" : $0.usedBy.joined(separator: ", "), String($0.targets.count),
             $0.configurations.joined(separator: ", "), $0.coverage.text]
        }, empty: "No test plans")
    }
}

struct TargetRow: Encodable {
    let kind: String
    let source: String
    let file: String
    let target: String
    let enabled: Bool
    let skipped: [String]
    let selected: [String]
}

struct Targets: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "targets",
        abstract: "The test targets of every test plan and of every scheme that uses no test plan."
    )

    @OptionGroup var options: ScanOptions

    func run() throws {
        let rows = try options.project().sources.flatMap { source in
            source.targets.map {
                TargetRow(kind: source.kind, source: source.name, file: source.file, target: $0.name, enabled: $0.enabled,
                          skipped: $0.skipped, selected: $0.selected)
            }
        }
        if options.json { return try printJSON(rows) }
        printTable(["KIND", "SOURCE", "TARGET", "ENABLED", "SKIPPED", "ONLY SELECTED"], rows.map {
            [$0.kind, $0.source, $0.target, $0.enabled ? "yes" : "no", String($0.skipped.count), $0.selected.isEmpty ? "-" : String($0.selected.count)]
        }, empty: "No test targets")
    }
}

struct Skipped: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skipped",
        abstract: "Every test that is skipped and every test target that is switched off.",
        discussion: "The ID is what `skip`, `unskip` and `check --allow` take. This command only lists; `check` is the gate."
    )

    @OptionGroup var options: ScanOptions

    func run() throws {
        let rows = try options.project().skipped()
        if options.json { return try printJSON(rows) }
        printTable(["ID", "STATE", "KIND", "SOURCE"], rows.map { [$0.id, $0.state, $0.kind, $0.source] }, empty: "Nothing is skipped")
    }
}

// MARK: Changing what runs

struct Skip: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skip",
        abstract: "Skip a test, or switch a whole test target off.",
        discussion: """
            The id is Target/Class/test(), Target/Class, or Target for the whole target, as `skipped` prints it.
            The tool does not know which tests exist: it writes the id you give.
            """
    )

    @Argument(help: "Target, Target/Class or Target/Class/test().")
    var id: String

    @OptionGroup var options: ScanOptions
    @OptionGroup var source: SourceOptions

    func run() throws {
        try change(skip: true, id: id, options: options, source: source)
    }
}

struct Unskip: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "unskip",
        abstract: "Let a skipped test run again, or switch a test target back on."
    )

    @Argument(help: "Target, Target/Class or Target/Class/test().")
    var id: String

    @OptionGroup var options: ScanOptions
    @OptionGroup var source: SourceOptions

    func run() throws {
        try change(skip: false, id: id, options: options, source: source)
    }
}

func change(skip: Bool, id: String, options: ScanOptions, source: SourceOptions) throws {
    let project = try options.project()
    let sources = try project.select(scheme: source.scheme, plan: source.plan, all: source.all)
    let changes = try project.setSkipped(skip, id: try TestID(id), in: sources)
    try finish(changes, sources, dryRun: source.dryRun, json: options.json)
}

// MARK: Coverage

struct CoverageRow: Encodable {
    let kind: String
    let source: String
    let file: String
    let enabled: Bool
    let targets: [String]
    /// False for a test plan that does not say, where the default (on) applies.
    let stated: Bool
    /// Test plan configurations that set coverage themselves.
    let overrides: [String: String]
}

struct CoverageShow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Whether running the tests gathers code coverage, per test plan and per scheme that uses no test plan."
    )

    @OptionGroup var options: ScanOptions

    func run() throws {
        let rows = try options.project().sources.map { source in
            CoverageRow(kind: source.kind, source: source.name, file: source.file, enabled: source.coverage.enabled,
                        targets: source.coverage.targets, stated: (source as? Plan)?.coverageIsStated ?? true,
                        overrides: (source as? Plan)?.coverageOverrides ?? [:])
        }
        if options.json { return try printJSON(rows) }
        printTable(["KIND", "SOURCE", "COVERAGE", "TARGETS", "FILE"], rows.map { row in
            var state = row.enabled ? "on" : "off"
            if !row.overrides.isEmpty {
                state += " (" + row.overrides.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ") + ")"
            }
            return [row.kind, row.source, state, row.enabled ? (row.targets.isEmpty ? "all" : row.targets.joined(separator: ", ")) : "-", row.file]
        }, empty: "No scheme or test plan")
    }
}

struct CoverageOn: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "on",
        abstract: "Make the tests gather code coverage.",
        discussion: "Without --targets or --all-targets, the targets already named stay; when none is named, coverage is for every target."
    )

    @OptionGroup var options: ScanOptions
    @OptionGroup var source: SourceOptions

    @Option(name: .long, parsing: .upToNextOption, help: "Gather coverage only for these targets.")
    var targets: [String] = []

    @Flag(name: .long, help: "Gather coverage for every target.")
    var allTargets = false

    func validate() throws {
        if allTargets, !targets.isEmpty { throw ValidationError("give --targets or --all-targets, not both") }
    }

    func run() throws {
        let project = try options.project()
        let sources = try project.select(scheme: source.scheme, plan: source.plan, all: source.all)
        let changes = try project.setCoverage(enabled: true, targets: allTargets ? [] : (targets.isEmpty ? nil : targets), in: sources)
        try finish(changes, sources, dryRun: source.dryRun, json: options.json)
    }
}

struct CoverageOff: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "off",
        abstract: "Stop the tests from gathering code coverage."
    )

    @OptionGroup var options: ScanOptions
    @OptionGroup var source: SourceOptions

    func run() throws {
        let project = try options.project()
        let sources = try project.select(scheme: source.scheme, plan: source.plan, all: source.all)
        let changes = try project.setCoverage(enabled: false, targets: nil, in: sources)
        try finish(changes, sources, dryRun: source.dryRun, json: options.json)
    }
}

struct ResultOptions: ParsableArguments {
    @Argument(help: "A result bundle (.xcresult), or a .json file with what Apple's tool printed for one.")
    var result: String

    @Flag(name: .long, help: "Print JSON.")
    var json = false
}

struct MeasuredOptions: ParsableArguments {
    @Option(name: .long, parsing: .upToNextOption, help: "Count only these targets. Default: every target except the test bundles.")
    var targets: [String] = []

    @Flag(name: .long, help: "Also count the test bundles (.xctest), which Xcode measures too.")
    var includeTests = false

    func report(_ path: String) throws -> CoverageReport {
        try CoverageReport(path: path, only: targets, includeTests: includeTests, relativeTo: FileManager.default.currentDirectoryPath)
    }
}

struct CoverageReportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "report",
        abstract: "The coverage a test run measured, per target, from its result bundle.",
        discussion: "The run must have gathered coverage: `xcode-tests coverage on`, or `xcodebuild test -enableCodeCoverage YES`."
    )

    @OptionGroup var options: ResultOptions
    @OptionGroup var measured: MeasuredOptions

    @Flag(name: .long, help: "List every file.")
    var files = false

    func run() throws {
        let report = try measured.report(options.result)
        if options.json { return try printJSON(report) }
        if files {
            printTable(["TARGET", "COVERAGE", "COVERED", "LINES", "FILE"], report.targets.flatMap { target in
                target.files.map { [target.name, percent($0.coverage), String($0.coveredLines), String($0.executableLines), $0.path] }
            }, empty: "No files measured")
        } else {
            printTable(["TARGET", "COVERAGE", "COVERED", "LINES"], report.targets.map {
                [$0.name, percent($0.coverage), String($0.coveredLines), String($0.executableLines)]
            }, empty: "No targets measured")
        }
        print("Total \(percent(report.coverage)): \(report.coveredLines) of \(plural(report.executableLines, "line"))")
    }
}

struct CoverageCheckReport: Encodable {
    let coverage: Double
    let coveredLines: Int
    let executableLines: Int
    let passed: Bool
    let shortfalls: [CoverageShortfall]
}

struct CoverageCheck: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Exit 3 when the coverage a test run measured is under a minimum.",
        discussion: "Minimums are per cent of executable lines, such as 80 or 72.5."
    )

    @OptionGroup var options: ResultOptions
    @OptionGroup var measured: MeasuredOptions

    @Option(name: .long, help: "The least coverage of everything counted, together.")
    var min: Double?

    @Option(name: .long, help: "The least coverage of one target, as Name=80. Can be given more than once.")
    var targetMin: [String] = []

    @Option(name: .long, help: "The least coverage of every file.")
    var fileMin: Double?

    private func targetMinimums() throws -> [String: Double] {
        var minimums: [String: Double] = [:]
        for entry in targetMin {
            let parts = entry.split(separator: "=", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, let value = Double(parts[1]) else {
                throw ValidationError("--target-min takes Name=80, not \"\(entry)\"")
            }
            minimums[String(parts[0])] = value
        }
        return minimums
    }

    func validate() throws {
        if min == nil, targetMin.isEmpty, fileMin == nil {
            throw ValidationError("give at least one of --min, --target-min and --file-min")
        }
        for value in [min, fileMin].compactMap({ $0 }) + Array(try targetMinimums().values) where !(0...100).contains(value) {
            throw ValidationError("a minimum is between 0 and 100")
        }
    }

    func run() throws {
        let report = try measured.report(options.result)
        let shortfalls = try report.shortfalls(minimum: min, targetMinimums: try targetMinimums(), fileMinimum: fileMin)
        if options.json {
            try printJSON(CoverageCheckReport(coverage: report.coverage, coveredLines: report.coveredLines,
                                              executableLines: report.executableLines, passed: shortfalls.isEmpty, shortfalls: shortfalls))
        } else {
            printTable(["SCOPE", "COVERAGE", "MINIMUM", "NAME"], shortfalls.map {
                [$0.scope, percent($0.coverage), percent($0.minimum), $0.name]
            }, empty: "Nothing is under its minimum")
            print("Total \(percent(report.coverage)): \(report.coveredLines) of \(plural(report.executableLines, "line"))")
        }
        if !shortfalls.isEmpty { throw ExitCode(3) }
    }
}

struct Coverage: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "coverage",
        abstract: "Code coverage: see or change whether tests gather it, and read or check what a run measured.",
        subcommands: [CoverageShow.self, CoverageOn.self, CoverageOff.self, CoverageReportCommand.self, CoverageCheck.self],
        defaultSubcommand: CoverageShow.self
    )
}

// MARK: Results

struct Results: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "results",
        abstract: "What a test run ended with, from its result bundle. Exits 3 when a test failed."
    )

    @OptionGroup var options: ResultOptions

    func run() throws {
        let results = try TestResults(path: options.result)
        if options.json {
            try printJSON(results)
        } else {
            printTable(["TARGET", "TEST", "MESSAGE"], results.failures.map { [$0.target, $0.id.isEmpty ? $0.name : $0.id, oneLine($0.message)] },
                       empty: "No failures")
            print("\(results.result): \(plural(results.total, "test")), \(results.passed) passed, \(results.failed) failed, "
                + "\(results.skipped) skipped, \(plural(results.expectedFailures, "expected failure"))")
        }
        if results.failed > 0 || results.result == "Failed" { throw ExitCode(3) }
    }
}

// MARK: Check

struct Check: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Find tests that were switched off, and schemes and test plans a pipeline cannot use.",
        discussion: """
            Errors: a skipped test or a switched-off test target that is not allowed, a scheme that names a test plan \
            that is not there, a scheme or test plan that cannot be read, and with --require-coverage, coverage that is off.
            Warnings: a scheme that is not shared, a test plan no scheme uses, a target that runs only selected tests, \
            an allowed id that nothing skips any more.
            Exits 3 when there are errors; with --strict, also when there are warnings.
            """
    )

    @OptionGroup var options: ScanOptions

    @Option(name: .long, parsing: .upToNextOption, help: "Ids that may stay skipped: Target, Target/Class or Target/Class/test().")
    var allow: [String] = []

    @Option(name: .long, help: "A file with one allowed id per line; lines that start with # are notes.")
    var allowFile: String?

    @Flag(name: .long, help: "Coverage must be on wherever tests run from.")
    var requireCoverage = false

    @Flag(name: .long, help: "Exit 3 for warnings too.")
    var strict = false

    func run() throws {
        var settings = CheckOptions()
        settings.allow = allow
        if let allowFile {
            guard let text = try? String(contentsOfFile: allowFile, encoding: .utf8) else {
                throw Failure("\(allowFile) cannot be read")
            }
            settings.allow += text.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        }
        settings.requireCoverage = requireCoverage
        let report = try options.project(complain: false).check(settings)
        if options.json {
            try printJSON(report)
        } else {
            printTable(["SEVERITY", "RULE", "ITEM", "FILE", "MESSAGE"],
                       report.problems.map { [$0.severity, $0.rule, $0.item.isEmpty ? "-" : $0.item, $0.file.isEmpty ? "-" : $0.file, oneLine($0.message)] },
                       empty: "No problems")
            print("\(plural(report.schemes, "scheme")), \(plural(report.plans, "test plan")), \(plural(report.errors, "error")), \(plural(report.warnings, "warning"))")
        }
        if report.errors > 0 || (strict && report.warnings > 0) { throw ExitCode(3) }
    }
}

// MARK: Skill

struct Skill: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skill",
        abstract: "Print the skill that tells an agent how to use this tool."
    )

    func run() throws {
        guard let binary = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw Failure("cannot tell where this command is installed")
        }
        let folder = binary.deletingLastPathComponent()
        let places = [
            "../share/xcode-tests/skills/xcode-tests/SKILL.md",  // Homebrew, make install
            "../../skills/xcode-tests/SKILL.md",                 // .build/release
            "../../../skills/xcode-tests/SKILL.md",              // .build/<arch>/release
        ]
        for place in places {
            let url = folder.appendingPathComponent(place).standardizedFileURL
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
                return
            }
        }
        throw Failure("SKILL.md is not installed next to this command; it is in the repository under skills/xcode-tests")
    }
}

struct XcodeTests: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "xcode-tests",
        abstract: "See and change which tests an Xcode project runs and whether it gathers coverage, and check what a run measured.",
        discussion: """
            It reads schemes and test plans, and the result bundle of a run. It does not run tests: xcodebuild does.
            Every command takes --json. The commands that write take --dry-run.
            Exit codes: 0 done, 1 could not, 2 wrong arguments, 3 problems found (check, coverage check, results).
            """,
        version: XcodeTestsVersion.number,
        subcommands: [Schemes.self, Plans.self, Targets.self, Skipped.self, Skip.self, Unskip.self, Coverage.self,
                      Results.self, Check.self, Skill.self]
    )
}

// MARK: Start

func fail(_ message: String, code: Int32) -> Never {
    if !message.isEmpty { FileHandle.standardError.write(Data((message + "\n").utf8)) }
    exit(code)
}

do {
    var command = try XcodeTests.parseAsRoot()
    try command.run()
} catch let failure as Failure {
    fail("error: \(failure.description)", code: 1)
} catch {
    let code = XcodeTests.exitCode(for: error)
    let message = XcodeTests.fullMessage(for: error)
    if code == .success {
        print(message)
        exit(0)
    }
    fail(message, code: code == .validationFailure ? 2 : code.rawValue)
}
