import Foundation

/// A `.xcscheme` file. Reading goes through an XML parser; writing changes only the lines
/// that hold the setting, so the rest of the file keeps the layout Xcode gave it.
public final class Scheme: TestSource {
    public let kind = "scheme"
    public let name: String
    public let file: String
    public let url: URL
    /// False for a scheme kept in one person's `xcuserdata`, which a pipeline does not get.
    public let shared: Bool
    /// The project, workspace or package that holds the scheme, from the scanned folder.
    public let container: String
    /// The folder a `container:` reference starts from.
    let base: URL

    private var text: String
    private let original: String

    public private(set) var hasTestAction = false
    public private(set) var coverage = CoverageSetting(enabled: false)
    public private(set) var targets: [TestTarget] = []
    /// The test plans the scheme names, as written: `container:App.xctestplan`.
    public private(set) var planReferences: [String] = []

    public init(url: URL, root: URL, shared: Bool, container: URL, base: URL) throws {
        self.url = url
        self.name = url.deletingPathExtension().lastPathComponent
        self.file = relativePath(url, to: root)
        self.shared = shared
        self.container = relativePath(container, to: root)
        self.base = base
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw Failure("\(file) cannot be read as text")
        }
        self.text = text
        self.original = text
        try parse()
    }

    /// Where each named test plan should be on disk.
    public var planFiles: [URL] {
        planReferences.map { reference in
            let path = reference.split(separator: ":", maxSplits: 1).last.map(String.init) ?? reference
            return (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
        }
    }

    public var isChanged: Bool { text != original }

    public func save() throws {
        guard isChanged else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            throw Failure("\(file) cannot be written: \(error.localizedDescription)")
        }
    }

    // MARK: Reading

    private func parse() throws {
        let document: XMLDocument
        do {
            document = try XMLDocument(xmlString: text)
        } catch {
            throw Failure("\(file) is not XML Xcode can read: \(error.localizedDescription)")
        }
        guard let root = document.rootElement(), root.name == "Scheme" else {
            throw Failure("\(file) is not a scheme")
        }
        guard let action = root.elements(forName: "TestAction").first else {
            hasTestAction = false
            coverage = CoverageSetting(enabled: false)
            targets = []
            planReferences = []
            return
        }
        hasTestAction = true
        func value(_ element: XMLElement, _ name: String) -> String { element.attribute(forName: name)?.stringValue ?? "" }

        let only = value(action, "onlyGenerateCoverageForSpecifiedTargets") == "YES"
        let named = action.elements(forName: "CodeCoverageTargets")
            .flatMap { $0.elements(forName: "BuildableReference") }
            .map { value($0, "BlueprintName") }
        coverage = CoverageSetting(enabled: value(action, "codeCoverageEnabled") == "YES", targets: only ? named : [])

        func tests(_ testable: XMLElement, _ list: String) -> [String] {
            testable.elements(forName: list).flatMap { $0.elements(forName: "Test") }.map { value($0, "Identifier") }
        }
        targets = action.elements(forName: "Testables").flatMap { $0.elements(forName: "TestableReference") }.map { testable in
            TestTarget(name: testable.elements(forName: "BuildableReference").first.map { value($0, "BlueprintName") } ?? "",
                       enabled: value(testable, "skipped") != "YES",
                       skipped: tests(testable, "SkippedTests"),
                       selected: tests(testable, "SelectedTests"))
        }
        planReferences = action.elements(forName: "TestPlans")
            .flatMap { $0.elements(forName: "TestPlanReference") }
            .map { value($0, "reference") }
    }

    // MARK: Writing

    public func setCoverage(_ setting: CoverageSetting, lookup: (String) -> TargetReference?) throws {
        guard hasTestAction else { throw Failure("\(file) has no test action") }
        try edit {
            var blocks: [[String]] = []
            for name in setting.targets {
                guard let block = buildableReference(named: name) else {
                    throw Failure("\(file): target \"\(name)\" is not in this scheme, so the scheme cannot ask for its coverage. "
                        + "Add the target to the scheme's Build action in Xcode first.")
                }
                blocks.append(block)
            }
            // Off takes the attribute out and on puts it in, as Xcode does.
            setAttribute("codeCoverageEnabled", to: setting.enabled ? "YES" : nil, inTag: try testActionTag(), after: ["shouldUseLaunchSchemeArgsEnv"])
            // Turning coverage off leaves the list of targets as it is.
            if setting.enabled {
                setAttribute("onlyGenerateCoverageForSpecifiedTargets", to: setting.targets.isEmpty ? nil : "YES",
                             inTag: try testActionTag(), after: ["codeCoverageEnabled"])
                // A list that is already right, or that NO makes idle, stays as it is.
                if !blocks.isEmpty, coverage.targets != setting.targets { try replaceCoverageTargets(blocks) }
            }
            try parse()
            guard coverage.enabled == setting.enabled, !setting.enabled || coverage.targets == setting.targets else {
                throw Failure("\(file) has a layout this tool cannot change safely; nothing was written")
            }
        }
    }

    public func setEnabled(_ enabled: Bool, target: String) throws {
        try edit {
            let block = try testable(target)
            guard let tag = match("<TestableReference\\b[^>]*>", in: block) else { throw Failure("\(file) cannot be changed safely") }
            setAttribute("skipped", to: enabled ? "NO" : "YES", inTag: tag.range, after: [])
            try parse()
            guard targets.first(where: { $0.name == target })?.enabled == enabled else {
                throw Failure("\(file) has a layout this tool cannot change safely; nothing was written")
            }
        }
    }

    public func setTests(skipped: [String], selected: [String], target: String) throws {
        guard let current = targets.first(where: { $0.name == target }) else { _ = try testable(target); return }
        try edit {
            for (list, ids, now) in [("SkippedTests", skipped, current.skipped), ("SelectedTests", selected, current.selected)] where ids != now {
                if let old = match("\\n[ \\t]*<\(list)>[\\s\\S]*?</\(list)>", in: try testable(target)) {
                    text = (text as NSString).replacingCharacters(in: old.range, with: "")
                }
                guard !ids.isEmpty else { continue }
                let block = try testable(target)
                guard let reference = match("</BuildableReference>", in: block) else {
                    throw Failure("\(file) has a layout this tool cannot change safely; nothing was written")
                }
                let indent = match("\\n([ \\t]*)<BuildableReference", in: block).map { (text as NSString).substring(with: $0.range(at: 1)) } ?? "            "
                var piece = "\n\(indent)<\(list)>"
                for id in ids {
                    piece += "\n\(indent)   <Test\n\(indent)      Identifier = \"\(Scheme.escape(id))\">\n\(indent)   </Test>"
                }
                piece += "\n\(indent)</\(list)>"
                text = (text as NSString).replacingCharacters(in: NSRange(location: reference.range.upperBound, length: 0), with: piece)
            }
            try parse()
            let after = targets.first(where: { $0.name == target })
            guard after?.skipped == skipped, after?.selected == selected else {
                throw Failure("\(file) has a layout this tool cannot change safely; nothing was written")
            }
        }
    }

    /// Runs a change; when it fails, the text is as it was before.
    private func edit(_ body: () throws -> Void) throws {
        let before = text
        do {
            try body()
        } catch {
            text = before
            try? parse()
            throw error
        }
    }

    private func match(_ pattern: String, in range: NSRange? = nil) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: range ?? NSRange(location: 0, length: (text as NSString).length))
    }

    private func matches(_ pattern: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private func testActionTag() throws -> NSRange {
        guard let tag = match("<TestAction\\b[^>]*>") else { throw Failure("\(file) has no test action") }
        return tag.range
    }

    private func nameAttribute(_ name: String) -> String {
        "BlueprintName\\s*=\\s*\"" + NSRegularExpression.escapedPattern(for: Scheme.escape(name)) + "\""
    }

    private func testable(_ target: String) throws -> NSRange {
        for block in matches("<TestableReference\\b[^>]*>[\\s\\S]*?</TestableReference>") where match(nameAttribute(target), in: block.range) != nil {
            return block.range
        }
        let names = targets.map(\.name).joined(separator: ", ")
        throw Failure("\(file) has no test target \"\(target)\"" + (names.isEmpty ? "" : ". It has: \(names)"))
    }

    /// The lines of the scheme's own reference to a target, without their indentation.
    private func buildableReference(named name: String) -> [String]? {
        for block in matches("<BuildableReference\\b[^>]*>\\s*</BuildableReference>") where match(nameAttribute(name), in: block.range) != nil {
            return (text as NSString).substring(with: block.range)
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return nil
    }

    private func replaceCoverageTargets(_ blocks: [[String]]) throws {
        if let old = match("\\n[ \\t]*<CodeCoverageTargets>[\\s\\S]*?</CodeCoverageTargets>") {
            text = (text as NSString).replacingCharacters(in: old.range, with: "")
        }
        guard !blocks.isEmpty else { return }
        let tag = try testActionTag()
        let string = text as NSString
        let lineStart = string.lineRange(for: NSRange(location: tag.location, length: 0)).location
        let indent = string.substring(with: NSRange(location: lineStart, length: tag.location - lineStart)) + "   "
        var piece = "\n\(indent)<CodeCoverageTargets>"
        for block in blocks {
            for (index, line) in block.enumerated() {
                let outer = index == 0 || line.hasPrefix("</")
                piece += "\n\(indent)\(outer ? "   " : "      ")\(line)"
            }
        }
        piece += "\n\(indent)</CodeCoverageTargets>"
        let end = match("</TestAction>").map(\.range.location) ?? string.length
        let inside = NSRange(location: tag.upperBound, length: max(0, end - tag.upperBound))
        let place = match("\\n[ \\t]*<(TestPlans|Testables)>", in: inside)?.range.location ?? tag.upperBound
        text = string.replacingCharacters(in: NSRange(location: place, length: 0), with: piece)
    }

    /// Sets, adds or (with nil) removes one attribute of a start tag.
    private func setAttribute(_ name: String, to value: String?, inTag tag: NSRange, after: [String]) {
        let string = text as NSString
        func attribute(_ other: String) -> NSTextCheckingResult? { match("\\s+\(other)\\s*=\\s*\"[^\"]*\"", in: tag) }
        if let existing = attribute(name) {
            guard let value else {
                text = string.replacingCharacters(in: existing.range, with: "")
                return
            }
            if let quoted = match("\"[^\"]*\"", in: existing.range) {
                text = string.replacingCharacters(in: quoted.range, with: "\"\(Scheme.escape(value))\"")
            }
            return
        }
        guard let value else { return }
        let selfClosing = string.substring(with: tag).hasSuffix("/>")
        let place = after.compactMap { attribute($0)?.range.upperBound }.first ?? tag.upperBound - (selfClosing ? 2 : 1)
        let indent = match("\\n([ \\t]+)\\w+\\s*=\\s*\"", in: tag).map { string.substring(with: $0.range(at: 1)) }
        let piece = indent.map { "\n\($0)\(name) = \"\(Scheme.escape(value))\"" } ?? " \(name) = \"\(Scheme.escape(value))\""
        text = string.replacingCharacters(in: NSRange(location: place, length: 0), with: piece)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
