import Foundation

/// Runs one of Apple's tools and gives what it printed.
enum Tool {
    static func output(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
        } catch {
            throw Failure("xcrun cannot be run: \(error.localizedDescription)")
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errors = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let said = String(decoding: errors.isEmpty ? data : errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure("xcrun \(arguments.prefix(2).joined(separator: " ")) failed" + (said.isEmpty ? "" : ": \(said)"))
        }
        return data
    }

    /// The JSON of a result bundle, or of a file that already holds what the tool prints.
    static func json(_ path: String, _ arguments: (String) -> [String], what: String) throws -> Data {
        let url = URL(fileURLWithPath: path)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
            throw Failure("\(path) does not exist")
        }
        if isFolder.boolValue { return try output(arguments(url.path)) }
        guard url.pathExtension == "json", let data = try? Data(contentsOf: url) else {
            throw Failure("\(path) is neither a result bundle (.xcresult) nor the JSON of \(what)")
        }
        return data
    }
}

func percent(_ covered: Int, _ executable: Int) -> Double {
    guard executable > 0 else { return 0 }
    return (Double(covered) / Double(executable) * 10_000).rounded() / 100
}

public struct CoverageFile: Encodable, Equatable {
    public var path: String
    public var coveredLines: Int
    public var executableLines: Int
    /// Per cent of executable lines that ran, two decimals.
    public var coverage: Double
}

public struct CoverageTarget: Encodable, Equatable {
    public var name: String
    public var coveredLines: Int
    public var executableLines: Int
    public var coverage: Double
    public var files: [CoverageFile]
}

/// One line of a coverage check that is under its minimum.
public struct CoverageShortfall: Encodable, Equatable {
    /// `total`, `target` or `file`.
    public var scope: String
    public var name: String
    public var coverage: Double
    public var minimum: Double
}

/// The coverage a test run measured, from its result bundle.
public struct CoverageReport: Encodable, Equatable {
    public var coveredLines: Int
    public var executableLines: Int
    public var coverage: Double
    public var targets: [CoverageTarget]

    private struct Raw: Decodable {
        struct Target: Decodable {
            var name: String
            var files: [File]?
            var coveredLines: Int?
            var executableLines: Int?
        }
        struct File: Decodable {
            var path: String
            var coveredLines: Int
            var executableLines: Int
        }
        var targets: [Target]
    }

    /// - Parameters:
    ///   - path: a `.xcresult`, or a `.json` file holding what `xcrun xccov view --report --json` prints.
    ///   - only: when not empty, the only targets that count; a name with or without its extension.
    ///   - includeTests: count the test bundles themselves, which Xcode also measures.
    ///   - relativeTo: file paths under this folder are shown from it.
    public init(path: String, only: [String] = [], includeTests: Bool = false, relativeTo folder: String? = nil) throws {
        let data: Data
        do {
            data = try Tool.json(path, { ["xccov", "view", "--report", "--json", $0] }, what: "a coverage report")
        } catch let failure as Failure where failure.description.contains("No coverage data") {
            throw Failure("\(path) holds no code coverage, because the run did not gather it: \(CoverageReport.howToGather)")
        }
        try self.init(json: data, only: only, includeTests: includeTests, relativeTo: folder)
    }

    static let howToGather = "turn it on with `xcode-tests coverage on`, or run xcodebuild test with -enableCodeCoverage YES"

    public init(json data: Data, only: [String] = [], includeTests: Bool = false, relativeTo folder: String? = nil) throws {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data) else {
            throw Failure("this is not a coverage report: the result bundle may come from a run without code coverage")
        }
        func bare(_ name: String) -> String { (name as NSString).deletingPathExtension }
        let unknown = only.filter { wanted in !raw.targets.contains { $0.name == wanted || bare($0.name) == wanted } }
        guard unknown.isEmpty else {
            throw Failure("no coverage for target \(unknown.map { "\"\($0)\"" }.joined(separator: ", ")). Measured: \(raw.targets.map(\.name).sorted().joined(separator: ", "))")
        }
        let base = folder.map { URL(fileURLWithPath: $0).standardizedFileURL.path + "/" }
        targets = raw.targets
            .filter { target in
                only.isEmpty ? (includeTests || !target.name.hasSuffix(".xctest")) : only.contains { $0 == target.name || $0 == bare(target.name) }
            }
            .map { target in
                let files = (target.files ?? []).map { file in
                    CoverageFile(path: base.flatMap { file.path.hasPrefix($0) ? String(file.path.dropFirst($0.count)) : nil } ?? file.path,
                                 coveredLines: file.coveredLines, executableLines: file.executableLines,
                                 coverage: percent(file.coveredLines, file.executableLines))
                }.sorted { $0.path < $1.path }
                let covered = target.files == nil ? target.coveredLines ?? 0 : files.reduce(0) { $0 + $1.coveredLines }
                let executable = target.files == nil ? target.executableLines ?? 0 : files.reduce(0) { $0 + $1.executableLines }
                return CoverageTarget(name: target.name, coveredLines: covered, executableLines: executable,
                                      coverage: percent(covered, executable), files: files)
            }
            .sorted { $0.name < $1.name }
        coveredLines = targets.reduce(0) { $0 + $1.coveredLines }
        executableLines = targets.reduce(0) { $0 + $1.executableLines }
        coverage = percent(coveredLines, executableLines)
    }

    /// What is under its minimum. The number compared is the one shown, with two decimals.
    public func shortfalls(minimum: Double?, targetMinimums: [String: Double] = [:], fileMinimum: Double? = nil) throws -> [CoverageShortfall] {
        func under(_ covered: Int, _ executable: Int, _ minimum: Double) -> Bool {
            percent(covered, executable) < minimum
        }
        var found: [CoverageShortfall] = []
        if let minimum, under(coveredLines, executableLines, minimum) {
            found.append(CoverageShortfall(scope: "total", name: "total", coverage: coverage, minimum: minimum))
        }
        for (name, minimum) in targetMinimums.sorted(by: { $0.key < $1.key }) {
            guard let target = targets.first(where: { $0.name == name || ($0.name as NSString).deletingPathExtension == name }) else {
                throw Failure("no coverage for target \"\(name)\". Measured: \(targets.map(\.name).joined(separator: ", "))")
            }
            if under(target.coveredLines, target.executableLines, minimum) {
                found.append(CoverageShortfall(scope: "target", name: target.name, coverage: target.coverage, minimum: minimum))
            }
        }
        if let fileMinimum {
            for target in targets {
                for file in target.files where file.executableLines > 0 && under(file.coveredLines, file.executableLines, fileMinimum) {
                    found.append(CoverageShortfall(scope: "file", name: file.path, coverage: file.coverage, minimum: fileMinimum))
                }
            }
        }
        return found
    }
}

public struct FailedTest: Encodable, Equatable {
    public var id: String
    public var target: String
    public var name: String
    public var message: String
}

/// What a test run ended with, from its result bundle.
public struct TestResults: Encodable, Equatable {
    /// `Passed`, `Failed`, `Skipped`, `Expected Failure` or `unknown`, as Xcode says it.
    public var result: String
    public var total: Int
    public var passed: Int
    public var failed: Int
    public var skipped: Int
    public var expectedFailures: Int
    public var failures: [FailedTest]

    private struct Raw: Decodable {
        struct Item: Decodable {
            var testName: String?
            var targetName: String?
            var failureText: String?
            var testIdentifierString: String?
        }
        var result: String
        var totalTestCount: Int
        var passedTests: Int
        var failedTests: Int
        var skippedTests: Int
        var expectedFailures: Int
        var testFailures: [Item]?
    }

    /// - Parameter path: a `.xcresult`, or a `.json` file holding what
    ///   `xcrun xcresulttool get test-results summary` prints.
    public init(path: String) throws {
        let data = try Tool.json(path, { ["xcresulttool", "get", "test-results", "summary", "--path", $0, "--compact"] }, what: "a test summary")
        try self.init(json: data)
    }

    public init(json data: Data) throws {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data) else {
            throw Failure("this is not a test summary: the result bundle may hold no test run")
        }
        result = raw.result
        total = raw.totalTestCount
        passed = raw.passedTests
        failed = raw.failedTests
        skipped = raw.skippedTests
        expectedFailures = raw.expectedFailures
        failures = (raw.testFailures ?? []).map {
            FailedTest(id: $0.testIdentifierString ?? "", target: $0.targetName ?? "", name: $0.testName ?? "",
                       message: ($0.failureText ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }.sorted { ($0.target, $0.id, $0.message) < ($1.target, $1.id, $1.message) }
    }
}
