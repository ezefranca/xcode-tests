import Foundation

/// Something `check` found.
public struct Problem: Encodable, Equatable {
    public var rule: String
    /// `error` or `warning`.
    public var severity: String
    public var file: String
    /// The test, target, scheme or plan it is about.
    public var item: String
    public var message: String
}

public struct CheckReport: Encodable {
    public var schemes: Int
    public var plans: Int
    public var errors: Int
    public var warnings: Int
    public var problems: [Problem]
}

public struct CheckOptions {
    /// Ids that may stay skipped or disabled: `Target`, `Target/Class`, `Target/Class/test()`.
    public var allow: [String] = []
    /// Coverage must be on wherever tests run from.
    public var requireCoverage = false

    public init() {}
}

/// A test that does not run, and where that is said.
public struct SkippedTest: Encodable, Equatable {
    public var id: String
    public var target: String
    /// Empty when the whole target is off.
    public var test: String
    /// `disabled` for a whole target, `skipped` for a test.
    public var state: String
    public var kind: String
    public var source: String
    public var file: String
}

/// Every scheme and test plan under a folder.
public final class TestProject {
    public let root: URL
    public private(set) var schemes: [Scheme] = []
    public private(set) var plans: [Plan] = []
    /// Files that are there but could not be read, with why.
    public private(set) var unreadable: [(file: String, reason: String)] = []
    private var projectFiles: [URL] = []

    static let dependencyFolders: Set<String> = [".build", "Carthage", "DerivedData", "Pods", "node_modules"]

    public init(path: String?, exclude: [String] = [], includeDependencies: Bool = false) throws {
        let given = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath).standardizedFileURL
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: given.path, isDirectory: &isFolder) else {
            throw Failure("\(given.path) does not exist")
        }
        guard isFolder.boolValue else { throw Failure("\(given.path) is not a folder") }
        // A project or workspace given by name: its folder is scanned, so test plans beside it are found.
        let container = ["xcodeproj", "xcworkspace"].contains(given.pathExtension)
        root = container ? given.deletingLastPathComponent() : given
        let root = self.root

        func children(_ folder: URL) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        func isDirectory(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        }
        func readSchemes(in holder: URL, container: URL, base: URL) {
            var folders = [(holder.appendingPathComponent("xcshareddata/xcschemes"), true)]
            for user in children(holder.appendingPathComponent("xcuserdata")) {
                folders.append((user.appendingPathComponent("xcschemes"), false))
            }
            for (folder, shared) in folders {
                for file in children(folder) where file.pathExtension == "xcscheme" {
                    do {
                        schemes.append(try Scheme(url: file, root: root, shared: shared, container: container, base: base))
                    } catch {
                        unreadable.append((relativePath(file, to: root), "\(error)"))
                    }
                }
            }
        }
        func walk(_ folder: URL) {
            for item in children(folder) {
                let name = item.lastPathComponent, relative = relativePath(item, to: root)
                if exclude.contains(name) || exclude.contains(relative) { continue }
                guard isDirectory(item) else {
                    if item.pathExtension == "xctestplan" {
                        do {
                            plans.append(try Plan(url: item, root: root))
                        } catch {
                            unreadable.append((relative, "\(error)"))
                        }
                    }
                    continue
                }
                if !includeDependencies, TestProject.dependencyFolders.contains(name) { continue }
                switch item.pathExtension {
                case "xcodeproj":
                    readSchemes(in: item, container: item, base: folder)
                    projectFiles.append(item.appendingPathComponent("project.pbxproj"))
                case "xcworkspace":
                    readSchemes(in: item, container: item, base: folder)
                default:
                    if name == ".swiftpm" {
                        // A Swift package keeps its schemes here; their references start at the package folder.
                        readSchemes(in: item.appendingPathComponent("xcode"), container: folder, base: folder)
                    } else if !name.hasPrefix(".") {
                        walk(item)
                    }
                }
            }
        }
        if container {
            // Only this project's or workspace's schemes, with every test plan of its folder.
            readSchemes(in: given, container: given, base: root)
            if given.pathExtension == "xcodeproj" { projectFiles.append(given.appendingPathComponent("project.pbxproj")) }
            let own = schemes
            walk(root)
            schemes = own
            projectFiles = Array(projectFiles.prefix(given.pathExtension == "xcodeproj" ? 1 : projectFiles.count))
        } else {
            walk(root)
        }
        schemes.sort { $0.file < $1.file }
        plans.sort { $0.file < $1.file }
        unreadable.sort { $0.file < $1.file }
    }

    // MARK: How schemes and plans belong together

    /// The test plans a scheme names that are on disk.
    public func plans(of scheme: Scheme) -> [Plan] {
        scheme.planFiles.compactMap { file in plans.first { $0.url.standardizedFileURL.path == file.path } }
    }

    /// Test plans a scheme names that are not on disk, as paths from the scanned folder.
    public func missingPlans(of scheme: Scheme) -> [String] {
        scheme.planFiles.filter { file in !plans.contains { $0.url.standardizedFileURL.path == file.path } }
            .map { relativePath($0, to: root) }
    }

    public func schemes(using plan: Plan) -> [Scheme] {
        schemes.filter { $0.planFiles.contains { $0.path == plan.url.standardizedFileURL.path } }
    }

    /// Where it is said which tests run: every test plan, and every scheme that names no test plan.
    public var sources: [TestSource] {
        let own: [TestSource] = schemes.filter { $0.hasTestAction && $0.planReferences.isEmpty }
        return (plans as [TestSource] + own).sorted { ($0.file, $0.kind) < ($1.file, $1.kind) }
    }

    /// The sources a command that writes should change.
    public func select(scheme: String?, plan: String?, all: Bool) throws -> [TestSource] {
        if [scheme != nil, plan != nil, all].filter({ $0 }).count > 1 {
            throw Failure("give one of --scheme, --plan and --all")
        }
        func one<T: TestSource>(_ wanted: String, _ list: [T], _ word: String) throws -> T {
            let found = list.filter { $0.name == wanted || $0.file == wanted }
            if found.count == 1 { return found[0] }
            if found.isEmpty {
                let names = Array(Set(list.map(\.name))).sorted().joined(separator: ", ")
                throw Failure("no \(word) named \"\(wanted)\"" + (names.isEmpty ? "" : ". There is: \(names)"))
            }
            throw Failure("\(found.count) \(word)s are named \"\(wanted)\": give the file instead, one of \(found.map(\.file).joined(separator: ", "))")
        }
        if let plan { return [try one(plan, plans, "test plan")] }
        if let scheme {
            let found = try one(scheme, schemes, "scheme")
            guard found.planReferences.isEmpty else {
                let names = plans(of: found).map(\.name) + missingPlans(of: found)
                throw Failure("scheme \"\(found.name)\" takes its tests from a test plan, so the setting lives there: use --plan \(names.joined(separator: " or --plan "))")
            }
            guard found.hasTestAction else { throw Failure("scheme \"\(found.name)\" has no test action") }
            return [found]
        }
        let every = sources
        if every.isEmpty { throw Failure("no scheme or test plan under \(root.path)") }
        if all || every.count == 1 { return every }
        let names = every.map { "--\($0.kind) \($0.name)" }.joined(separator: ", ")
        throw Failure("there are \(every.count) places that say which tests run: choose one (\(names)) or give --all")
    }

    // MARK: Coverage

    /// A target of a project in the scanned folder, for a test plan that does not name it yet.
    public func target(named name: String) -> TargetReference? {
        let pattern = "([0-9A-Fa-f]{24}) /\\* " + NSRegularExpression.escapedPattern(for: name) + " \\*/ = \\{\\s*isa = PBX(Native|Aggregate|Legacy)Target;"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for file in projectFiles.sorted(by: { $0.path < $1.path }) {
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { continue }
            return TargetReference(name: name, identifier: (text as NSString).substring(with: match.range(at: 1)),
                                   project: file.deletingLastPathComponent().lastPathComponent)
        }
        return nil
    }

    /// Turns coverage on or off. `targets` nil keeps the targets the source already names.
    public func setCoverage(enabled: Bool, targets: [String]?, in sources: [TestSource]) throws -> [Change] {
        try sources.map { source in
            let before = source.coverage
            let wanted = CoverageSetting(enabled: enabled, targets: enabled ? (targets ?? before.targets) : [])
            try source.setCoverage(wanted, lookup: target(named:))
            return Change(kind: source.kind, source: source.name, file: source.file, item: "coverage",
                          from: before.text, to: source.coverage.text, changed: source.isChanged)
        }
    }

    // MARK: Skipping

    private static func same(_ one: String, _ other: String) -> Bool {
        func bare(_ text: String) -> String { text.hasSuffix("()") ? String(text.dropLast(2)) : text }
        return bare(one) == bare(other)
    }

    /// True when `entry` is the test or the class that holds it.
    private static func covers(_ entry: String, _ test: String) -> Bool {
        same(entry, test) || test.hasPrefix(entry + "/")
    }

    /// Every test and target that does not run, in the id form the other commands take.
    public func skipped() -> [SkippedTest] {
        var rows: [SkippedTest] = []
        for source in sources {
            for target in source.targets {
                if !target.enabled {
                    rows.append(SkippedTest(id: target.name, target: target.name, test: "", state: "disabled",
                                            kind: source.kind, source: source.name, file: source.file))
                }
                for test in target.skipped {
                    rows.append(SkippedTest(id: target.name + "/" + test, target: target.name, test: test, state: "skipped",
                                            kind: source.kind, source: source.name, file: source.file))
                }
            }
        }
        return rows.sorted { ($0.file, $0.id) < ($1.file, $1.id) }
    }

    /// Skips a test or switches a target off (`skip` true), or the other way round.
    public func setSkipped(_ skip: Bool, id: TestID, in sources: [TestSource]) throws -> [Change] {
        var changes: [Change] = []
        for source in sources {
            guard let target = source.targets.first(where: { $0.name == id.target }) else { continue }
            let from: String
            if id.test.isEmpty {
                from = target.enabled ? "enabled" : "disabled"
                if target.enabled == skip { try source.setEnabled(!skip, target: target.name) }
            } else if !target.selected.isEmpty {
                // This target runs only the tests it lists: skipping is taking the test off that list.
                let listed = target.selected.contains { TestProject.same($0, id.test) }
                from = listed ? "runs" : "skipped"
                if skip, listed {
                    let left = target.selected.filter { !TestProject.same($0, id.test) }
                    guard !left.isEmpty else {
                        throw Failure("\(source.file): \(id.text) is the only test \"\(target.name)\" runs; switch the target off with `skip \(target.name)`")
                    }
                    try source.setTests(skipped: target.skipped, selected: left, target: target.name)
                } else if !skip, !listed {
                    try source.setTests(skipped: target.skipped, selected: target.selected + [id.test], target: target.name)
                }
            } else {
                let entry = target.skipped.first { TestProject.covers($0, id.test) }
                from = entry == nil ? "runs" : "skipped"
                if skip, entry == nil {
                    try source.setTests(skipped: target.skipped + [id.test], selected: [], target: target.name)
                } else if !skip, let entry {
                    guard TestProject.same(entry, id.test) else {
                        throw Failure("\(source.file): \(id.text) is skipped because \(target.name)/\(entry) is; unskip that")
                    }
                    try source.setTests(skipped: target.skipped.filter { !TestProject.same($0, id.test) }, selected: [], target: target.name)
                }
            }
            let to = id.test.isEmpty ? (skip ? "disabled" : "enabled") : (skip ? "skipped" : "runs")
            changes.append(Change(kind: source.kind, source: source.name, file: source.file, item: id.text,
                                  from: from, to: to, changed: from != to))
        }
        guard !changes.isEmpty else {
            let names = Array(Set(sources.flatMap { $0.targets.map(\.name) })).sorted().joined(separator: ", ")
            throw Failure("no test target named \"\(id.target)\"" + (names.isEmpty ? "" : ". There is: \(names)"))
        }
        return changes
    }

    // MARK: Check

    public func check(_ options: CheckOptions = CheckOptions()) -> CheckReport {
        var problems: [Problem] = []
        func add(_ rule: String, _ severity: String, _ file: String, _ item: String, _ message: String) {
            problems.append(Problem(rule: rule, severity: severity, file: file, item: item, message: message))
        }
        for (file, reason) in unreadable {
            add("unreadable", "error", file, "", reason)
        }
        for scheme in schemes {
            for missing in missingPlans(of: scheme) {
                add("plan-missing", "error", scheme.file, scheme.name, "names the test plan \(missing), which is not there")
            }
            if !scheme.shared {
                add("scheme-not-shared", "warning", scheme.file, scheme.name,
                    "is kept in one person's xcuserdata; a pipeline and other people do not get it")
            }
        }
        for plan in plans where schemes(using: plan).isEmpty {
            add("plan-unused", "warning", plan.file, plan.name, "no scheme names this test plan")
        }
        var used = Set<String>()
        for row in skipped() {
            if let allowed = options.allow.first(where: { TestProject.covers($0, row.id) }) {
                used.insert(allowed)
                continue
            }
            if row.test.isEmpty {
                add("target-disabled", "error", row.file, row.id, "the whole test target is switched off")
            } else {
                add("test-skipped", "error", row.file, row.id, "the test is skipped")
            }
        }
        for entry in options.allow where !used.contains(entry) {
            add("allow-not-used", "warning", "", entry, "is allowed to be skipped but nothing skips it any more")
        }
        for source in sources {
            for target in source.targets where !target.selected.isEmpty {
                add("selected-only", "warning", source.file, target.name,
                    "runs only the \(target.selected.count) test\(target.selected.count == 1 ? "" : "s") it lists; new tests do not run")
            }
            if options.requireCoverage, !source.targets.isEmpty, !source.coverage.enabled {
                add("coverage-off", "error", source.file, source.name, "code coverage is off")
            }
            if let plan = source as? Plan {
                for (name, text) in plan.coverageOverrides.sorted(by: { $0.key < $1.key }) where text != plan.coverage.text {
                    if options.requireCoverage, text == "off" {
                        add("coverage-off", "error", plan.file, plan.name + " (" + name + ")", "code coverage is off in this configuration")
                    }
                }
            }
        }
        problems.sort { ($0.severity, $0.file, $0.rule, $0.item) < ($1.severity, $1.file, $1.rule, $1.item) }
        let errors = problems.filter { $0.severity == "error" }.count
        return CheckReport(schemes: schemes.count, plans: plans.count, errors: errors,
                           warnings: problems.count - errors, problems: problems)
    }
}
