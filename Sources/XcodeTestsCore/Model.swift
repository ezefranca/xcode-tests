import Foundation

/// Something the tool could not do. The command prints it as `error: …` and exits 1.
public struct Failure: Error, CustomStringConvertible, Equatable {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// Whether running the tests gathers code coverage, and for which targets.
public struct CoverageSetting: Encodable, Equatable {
    public var enabled: Bool
    /// The only targets coverage is gathered for. Empty: every target.
    public var targets: [String]

    public init(enabled: Bool, targets: [String] = []) {
        self.enabled = enabled
        self.targets = targets
    }

    public var text: String {
        guard enabled else { return "off" }
        return targets.isEmpty ? "on" : "on: " + targets.joined(separator: ", ")
    }
}

/// A test target as a scheme or a test plan lists it.
public struct TestTarget: Encodable, Equatable {
    public var name: String
    /// False when the whole target is switched off.
    public var enabled: Bool
    /// Tests that do not run: `Class`, `Class/test()` or `Class/test`, as the file writes them.
    public var skipped: [String]
    /// When not empty, only these tests run.
    public var selected: [String]

    public init(name: String, enabled: Bool = true, skipped: [String] = [], selected: [String] = []) {
        self.name = name
        self.enabled = enabled
        self.skipped = skipped
        self.selected = selected
    }
}

/// One place that says which tests run: a test plan, or a scheme that uses no test plan.
public protocol TestSource: AnyObject {
    /// `plan` or `scheme`.
    var kind: String { get }
    var name: String { get }
    /// Path from the scanned folder.
    var file: String { get }
    var coverage: CoverageSetting { get }
    var targets: [TestTarget] { get }
    var isChanged: Bool { get }

    func setCoverage(_ setting: CoverageSetting, lookup: (String) -> TargetReference?) throws
    func setEnabled(_ enabled: Bool, target: String) throws
    func setTests(skipped: [String], selected: [String], target: String) throws
    func save() throws
}

/// What a test plan needs to name a target that is not one of its test targets.
public struct TargetReference: Equatable {
    public var name: String
    public var identifier: String
    /// The file name of the project that holds it, such as `App.xcodeproj`.
    public var project: String

    public init(name: String, identifier: String, project: String) {
        self.name = name
        self.identifier = identifier
        self.project = project
    }
}

/// One thing a command changed, or would change.
public struct Change: Encodable, Equatable {
    public var kind: String
    public var source: String
    public var file: String
    /// What was changed: `coverage`, or the id of a test or target.
    public var item: String
    public var from: String
    public var to: String
    public var changed: Bool
}

/// The id every command uses for a test: `Target`, `Target/Class` or `Target/Class/test()`.
public struct TestID: Equatable {
    public var target: String
    /// Empty for the whole target.
    public var test: String

    public init(_ text: String) throws {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, !first.isEmpty, parts.count == 1 || !parts[1].isEmpty else {
            throw Failure("\"\(text)\" is not a test id: write Target, Target/Class or Target/Class/test()")
        }
        target = first
        test = parts.count == 2 ? parts[1] : ""
    }

    public var text: String { test.isEmpty ? target : target + "/" + test }
}

func relativePath(_ url: URL, to root: URL) -> String {
    let path = url.standardizedFileURL.path, base = root.standardizedFileURL.path
    if path == base { return "." }
    return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
}
