import Foundation

/// A `.xctestplan` file: JSON, written back with the serializer and key order Xcode uses.
public final class Plan: TestSource {
    /// What a test plan does when it says nothing about coverage.
    public static let coverageWhenNotStated = true

    public let kind = "plan"
    public let name: String
    public let file: String
    public let url: URL

    private var object: [String: Any]
    private let originalText: String
    /// What the file said when it was read.
    private var first: Snapshot

    public private(set) var coverage = CoverageSetting(enabled: false)
    /// False when the file says nothing about coverage and the default applies.
    public private(set) var coverageIsStated = false
    public private(set) var targets: [TestTarget] = []
    public private(set) var configurations: [String] = []
    /// Configurations that set coverage themselves, with what they set.
    public private(set) var coverageOverrides: [String: String] = [:]
    /// Targets whose lists of tests are in a form this tool reads but does not write.
    private var readOnlyLists: Set<String> = []

    private struct Snapshot: Equatable {
        var coverage: CoverageSetting
        var stated: Bool
        var targets: [TestTarget]
    }

    public init(url: URL, root: URL) throws {
        self.url = url
        self.name = url.deletingPathExtension().lastPathComponent
        self.file = relativePath(url, to: root)
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            throw Failure("\(relativePath(url, to: root)) cannot be read as text")
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure("\(relativePath(url, to: root)) is not the JSON of a test plan")
        }
        self.object = object
        self.originalText = text
        self.first = Snapshot(coverage: CoverageSetting(enabled: false), stated: false, targets: [])
        parse()
        self.first = Snapshot(coverage: coverage, stated: coverageIsStated, targets: targets)
    }

    public var isChanged: Bool {
        Snapshot(coverage: coverage, stated: coverageIsStated, targets: targets) != first
    }

    public func save() throws {
        guard isChanged else { return }
        var options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
        if !originalText.contains("\\/") { options.insert(.withoutEscapingSlashes) }
        do {
            var data = try JSONSerialization.data(withJSONObject: object, options: options)
            if originalText.hasSuffix("\n") { data.append(0x0A) }
            try data.write(to: url, options: .atomic)
        } catch {
            throw Failure("\(file) cannot be written: \(error.localizedDescription)")
        }
    }

    // MARK: Reading

    private static func coverage(_ value: Any?) -> CoverageSetting? {
        if let targets = (value as? [String: Any])?["targets"] as? [[String: Any]] {
            return CoverageSetting(enabled: true, targets: targets.compactMap { $0["name"] as? String })
        }
        if value is [String: Any] { return CoverageSetting(enabled: true) }
        if let enabled = value as? Bool { return CoverageSetting(enabled: enabled) }
        return nil
    }

    /// A list of tests: Xcode writes plain ids. Any other form is read as far as it is understood.
    private static func tests(_ value: Any?) -> (ids: [String], writable: Bool) {
        guard let value else { return ([], true) }
        if let ids = value as? [String] { return (ids, true) }
        var ids: [String] = []
        for suite in (value as? [String: Any])?["suites"] as? [[String: Any]] ?? [] {
            guard let name = suite["name"] as? String else { continue }
            let functions = suite["testFunctions"] as? [String] ?? []
            ids += functions.isEmpty ? [name] : functions.map { name + "/" + $0 }
        }
        return (ids, false)
    }

    private func parse() {
        let stated = Plan.coverage((object["defaultOptions"] as? [String: Any])?["codeCoverage"])
        coverageIsStated = stated != nil
        coverage = stated ?? CoverageSetting(enabled: Plan.coverageWhenNotStated)
        configurations = []
        coverageOverrides = [:]
        for configuration in object["configurations"] as? [[String: Any]] ?? [] {
            let name = configuration["name"] as? String ?? ""
            configurations.append(name)
            if let own = Plan.coverage((configuration["options"] as? [String: Any])?["codeCoverage"]) {
                coverageOverrides[name] = own.text
            }
        }
        readOnlyLists = []
        targets = (object["testTargets"] as? [[String: Any]] ?? []).map { entry in
            let name = (entry["target"] as? [String: Any])?["name"] as? String ?? ""
            let skipped = Plan.tests(entry["skippedTests"]), selected = Plan.tests(entry["selectedTests"])
            if !skipped.writable || !selected.writable { readOnlyLists.insert(name) }
            return TestTarget(name: name, enabled: entry["enabled"] as? Bool ?? true, skipped: skipped.ids, selected: selected.ids)
        }
    }

    // MARK: Writing

    /// Every target the plan already names, with the words it uses for it.
    private func knownReferences() -> [[String: Any]] {
        let tested = (object["testTargets"] as? [[String: Any]] ?? []).compactMap { $0["target"] as? [String: Any] }
        var all = ((object["defaultOptions"] as? [String: Any])?["codeCoverage"] as? [String: Any])?["targets"] as? [[String: Any]] ?? []
        for configuration in object["configurations"] as? [[String: Any]] ?? [] {
            all += ((configuration["options"] as? [String: Any])?["codeCoverage"] as? [String: Any])?["targets"] as? [[String: Any]] ?? []
        }
        return all + tested
    }

    public func setCoverage(_ setting: CoverageSetting, lookup: (String) -> TargetReference?) throws {
        var options = object["defaultOptions"] as? [String: Any] ?? [:]
        if !setting.enabled {
            options["codeCoverage"] = false
        } else if setting.targets.isEmpty {
            options["codeCoverage"] = true
        } else {
            let known = knownReferences()
            var references: [[String: Any]] = []
            for name in setting.targets {
                if let reference = known.first(where: { $0["name"] as? String == name }) {
                    references.append(reference)
                    continue
                }
                guard let found = lookup(name) else {
                    throw Failure("\(file): no target named \"\(name)\" in this plan or in a project of the scanned folder")
                }
                // The plan's own way of naming that project is reused; it is never guessed.
                guard let container = known.compactMap({ $0["containerPath"] as? String })
                    .first(where: { ($0 as NSString).lastPathComponent == found.project || $0.hasSuffix(":" + found.project) }) else {
                    throw Failure("\(file) names no target of \(found.project) yet, so this tool cannot tell how the plan refers to that project. "
                        + "Add \"\(name)\" to the plan's coverage targets once in Xcode.")
                }
                references.append(["containerPath": container, "identifier": found.identifier, "name": found.name])
            }
            options["codeCoverage"] = ["targets": references]
        }
        object["defaultOptions"] = options
        parse()
    }

    private func changeTarget(_ target: String, _ change: (inout [String: Any]) -> Void) throws {
        var entries = object["testTargets"] as? [[String: Any]] ?? []
        guard let index = entries.firstIndex(where: { ($0["target"] as? [String: Any])?["name"] as? String == target }) else {
            let names = targets.map(\.name).joined(separator: ", ")
            throw Failure("\(file) has no test target \"\(target)\"" + (names.isEmpty ? "" : ". It has: \(names)"))
        }
        change(&entries[index])
        object["testTargets"] = entries
        parse()
    }

    public func setEnabled(_ enabled: Bool, target: String) throws {
        try changeTarget(target) { entry in
            // Xcode writes the key only for a target that is switched off.
            entry["enabled"] = enabled ? nil : false
        }
    }

    public func setTests(skipped: [String], selected: [String], target: String) throws {
        guard !readOnlyLists.contains(target) else {
            throw Failure("\(file) lists the tests of \"\(target)\" in a form this tool does not write; change it in Xcode")
        }
        try changeTarget(target) { entry in
            entry["skippedTests"] = skipped.isEmpty ? nil : skipped
            entry["selectedTests"] = selected.isEmpty ? nil : selected
        }
    }
}
