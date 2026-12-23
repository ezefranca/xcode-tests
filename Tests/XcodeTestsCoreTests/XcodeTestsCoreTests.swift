import XCTest
@testable import XcodeTestsCore

/// Works on a copy of Examples: a made-up project with schemes and test plans that have something of every kind.
final class XcodeTestsCoreTests: XCTestCase {
    static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var folder: URL!

    private let legacy = "App.xcodeproj/xcshareddata/xcschemes/Legacy.xcscheme"
    private let scratch = "App.xcodeproj/xcuserdata/dev.xcuserdatad/xcschemes/Scratch.xcscheme"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("xcode-tests-core-" + UUID().uuidString)
        try FileManager.default.copyItem(at: Self.repository.appendingPathComponent("Examples"), to: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func project() throws -> TestProject { try TestProject(path: folder.path) }

    private func text(_ file: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    }

    /// The lines one text has and the other has not.
    private func changedLines(_ before: String, _ after: String) -> (removed: [String], added: [String]) {
        let difference = after.components(separatedBy: "\n").difference(from: before.components(separatedBy: "\n"))
        var removed: [String] = [], added: [String] = []
        for change in difference {
            switch change {
            case .remove(_, let line, _): removed.append(line.trimmingCharacters(in: .whitespaces))
            case .insert(_, let line, _): added.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        return (removed, added)
    }

    private func assertFails(_ expected: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertTrue("\(error)".contains(expected), "\"\(error)\" does not say \"\(expected)\"", file: file, line: line)
        }
    }

    // MARK: Reading

    func testReadsSchemesAndWhereTheirTestsComeFrom() throws {
        let project = try project()
        XCTAssertEqual(project.schemes.map(\.name), ["App", "Legacy", "Nightly", "Scratch"])
        XCTAssertEqual(project.schemes.map(\.shared), [true, true, true, false])
        XCTAssertEqual(project.schemes.map(\.container), Array(repeating: "App.xcodeproj", count: 4))
        XCTAssertEqual(project.plans(of: project.schemes[0]).map(\.name), ["App", "Smoke"])
        XCTAssertEqual(project.missingPlans(of: project.schemes[2]), ["Nightly.xctestplan"])
        let legacy = project.schemes[1]
        XCTAssertEqual(legacy.coverage, CoverageSetting(enabled: true, targets: ["App"]))
        XCTAssertEqual(legacy.targets, [
            TestTarget(name: "AppTests", skipped: ["LoginTests/testSlowLogin()"]),
            TestTarget(name: "AppUITests", enabled: false),
        ])
        XCTAssertTrue(project.unreadable.isEmpty)
    }

    func testReadsTestPlans() throws {
        let project = try project()
        XCTAssertEqual(project.plans.map(\.name), ["App", "Old", "Smoke"])
        let app = project.plans[0], old = project.plans[1], smoke = project.plans[2]
        XCTAssertEqual(app.coverage, CoverageSetting(enabled: true, targets: ["App"]))
        XCTAssertEqual(app.configurations, ["English", "Portuguese"])
        XCTAssertEqual(app.targets[0], TestTarget(name: "AppTests", skipped: ["CheckoutTests/testRefund()", "LegacyTests"]))
        // A plan that says nothing gathers coverage: checked with xcodebuild, see the README.
        XCTAssertEqual(old.coverage, CoverageSetting(enabled: true))
        XCTAssertFalse(old.coverageIsStated)
        XCTAssertEqual(smoke.coverage, CoverageSetting(enabled: false))
        XCTAssertEqual(smoke.targets, [TestTarget(name: "AppUITests", selected: ["SmokeTests/testLaunch()"])])
        XCTAssertEqual(project.schemes(using: app).map(\.name), ["App"])
        XCTAssertEqual(project.schemes(using: old).map(\.name), [])
        // Sources: every plan, and the schemes that name no plan.
        XCTAssertEqual(project.sources.map { "\($0.kind) \($0.name)" }, ["scheme Legacy", "scheme Scratch", "plan App", "plan Old", "plan Smoke"])
    }

    func testAProjectGivenByNameAndFoldersLeftOut() throws {
        let one = try TestProject(path: folder.appendingPathComponent("App.xcodeproj").path)
        XCTAssertEqual(one.schemes.count, 4)
        XCTAssertEqual(one.plans.count, 3)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Pods"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("Old.xctestplan"), to: folder.appendingPathComponent("Pods/Pod.xctestplan"))
        try Data("{".utf8).write(to: folder.appendingPathComponent("Broken.xctestplan"))
        let project = try project()
        XCTAssertEqual(project.plans.map(\.name), ["App", "Old", "Smoke"])
        XCTAssertEqual(project.unreadable.map(\.file), ["Broken.xctestplan"])
        XCTAssertEqual(try TestProject(path: folder.path, includeDependencies: true).plans.count, 4)
        XCTAssertEqual(try TestProject(path: folder.path, exclude: ["Old.xctestplan", "Broken.xctestplan"]).plans.map(\.name), ["App", "Smoke"])
        assertFails("does not exist") { _ = try TestProject(path: self.folder.path + "/nowhere") }
    }

    // MARK: Skipped tests and check

    func testSkippedListsWhatDoesNotRun() throws {
        let rows = try project().skipped()
        XCTAssertEqual(rows.map(\.id), ["AppTests/LoginTests/testSlowLogin()", "AppUITests", "AppTests/CheckoutTests/testRefund()", "AppTests/LegacyTests"])
        XCTAssertEqual(rows.map(\.state), ["skipped", "disabled", "skipped", "skipped"])
        XCTAssertEqual(rows.map(\.source), ["Legacy", "Legacy", "App", "App"])
    }

    func testCheckFindsWhatAPipelineShouldStopOn() throws {
        let report = try project().check()
        XCTAssertEqual([report.schemes, report.plans, report.errors, report.warnings], [4, 3, 5, 3])
        XCTAssertEqual(report.problems.map(\.rule), ["target-disabled", "test-skipped", "plan-missing", "test-skipped", "test-skipped",
                                                    "scheme-not-shared", "plan-unused", "selected-only"])
        var options = CheckOptions()
        // A class allows its tests; a test with or without () is the same test.
        options.allow = ["AppUITests", "AppTests/LoginTests", "AppTests/CheckoutTests/testRefund", "AppTests/Gone"]
        let allowed = try project().check(options)
        XCTAssertEqual(allowed.problems.filter { $0.severity == "error" }.map(\.item), ["Nightly", "AppTests/LegacyTests"])
        XCTAssertEqual(allowed.problems.first { $0.rule == "allow-not-used" }?.item, "AppTests/Gone")
        options.requireCoverage = true
        let covered = try project().check(options)
        XCTAssertEqual(covered.problems.filter { $0.rule == "coverage-off" }.map(\.item), ["Scratch", "Smoke"])
    }

    // MARK: Choosing what to change

    func testSelectingASource() throws {
        let project = try project()
        XCTAssertEqual(try project.select(scheme: nil, plan: "Smoke", all: false).map(\.name), ["Smoke"])
        XCTAssertEqual(try project.select(scheme: nil, plan: "Smoke.xctestplan", all: false).map(\.name), ["Smoke"])
        XCTAssertEqual(try project.select(scheme: "Legacy", plan: nil, all: false).map(\.kind), ["scheme"])
        XCTAssertEqual(try project.select(scheme: nil, plan: nil, all: true).count, 5)
        assertFails("use --plan App or --plan Smoke") { _ = try project.select(scheme: "App", plan: nil, all: false) }
        assertFails("choose one") { _ = try project.select(scheme: nil, plan: nil, all: false) }
        assertFails("no test plan named \"Nope\"") { _ = try project.select(scheme: nil, plan: "Nope", all: false) }
        assertFails("give one of") { _ = try project.select(scheme: "Legacy", plan: "App", all: false) }
    }

    func testTestIds() throws {
        XCTAssertEqual(try TestID("AppTests"), try TestID("AppTests"))
        XCTAssertEqual(try TestID("AppTests").test, "")
        let id = try TestID("AppTests/LoginTests/testLogin()")
        XCTAssertEqual([id.target, id.test, id.text], ["AppTests", "LoginTests/testLogin()", "AppTests/LoginTests/testLogin()"])
        assertFails("not a test id") { _ = try TestID("") }
        assertFails("not a test id") { _ = try TestID("AppTests/") }
    }

    // MARK: Changing a scheme

    func testSchemeCoverageChangesOnlyItsLines() throws {
        let before = try text(legacy)
        var project = try project()
        var changes = try project.setCoverage(enabled: false, targets: nil, in: try project.select(scheme: "Legacy", plan: nil, all: false))
        XCTAssertEqual(changes.map { [$0.from, $0.to] }, [["on: App", "off"]])
        XCTAssertTrue(changes[0].changed)
        try project.schemes[1].save()
        let off = try text(legacy)
        XCTAssertEqual(changedLines(before, off).removed, ["codeCoverageEnabled = \"YES\""])
        XCTAssertEqual(changedLines(before, off).added, [])

        // On again, saying nothing about targets: the targets it named stay, and the file is what it was.
        project = try self.project()
        changes = try project.setCoverage(enabled: true, targets: nil, in: try project.select(scheme: "Legacy", plan: nil, all: false))
        XCTAssertEqual(changes[0].to, "on: App")
        try project.schemes[1].save()
        XCTAssertEqual(try text(legacy), before)

        // For every target.
        project = try self.project()
        _ = try project.setCoverage(enabled: true, targets: [], in: [project.schemes[1]])
        try project.schemes[1].save()
        XCTAssertEqual(try self.project().schemes[1].coverage, CoverageSetting(enabled: true))
        XCTAssertEqual(changedLines(before, try text(legacy)).added, ["codeCoverageEnabled = \"YES\">"])
    }

    func testSchemeCoverageForNamedTargets() throws {
        let before = try text(scratch)
        let project = try project()
        let scheme = project.schemes[3]
        _ = try project.setCoverage(enabled: true, targets: ["App"], in: [scheme])
        try scheme.save()
        let after = try text(scratch)
        XCTAssertEqual(try self.project().schemes[3].coverage, CoverageSetting(enabled: true, targets: ["App"]))
        let expected = [
            "      shouldUseLaunchSchemeArgsEnv = \"YES\"",
            "      codeCoverageEnabled = \"YES\"",
            "      onlyGenerateCoverageForSpecifiedTargets = \"YES\">",
            "      <CodeCoverageTargets>",
            "         <BuildableReference",
            "            BuildableIdentifier = \"primary\"",
            "            BlueprintIdentifier = \"A10000000000000000000001\"",
            "            BuildableName = \"App.app\"",
            "            BlueprintName = \"App\"",
            "            ReferencedContainer = \"container:App.xcodeproj\">",
            "         </BuildableReference>",
            "      </CodeCoverageTargets>",
            "      <Testables>",
        ].joined(separator: "\n")
        XCTAssertTrue(after.contains(expected), after)
        XCTAssertEqual(changedLines(before, after).removed, ["shouldUseLaunchSchemeArgsEnv = \"YES\">"])
        // A target the scheme does not hold cannot be named, and nothing is half changed.
        let again = try self.project()
        assertFails("is not in this scheme") { _ = try again.setCoverage(enabled: true, targets: ["Settings"], in: [again.schemes[3]]) }
        XCTAssertFalse(again.schemes[3].isChanged)
    }

    func testSchemeSkipAndUnskip() throws {
        let before = try text(legacy)
        var project = try project()
        var scheme = project.schemes[1]
        var changes = try project.setSkipped(true, id: try TestID("AppTests/CartTests/testEmpty()"), in: [scheme])
        XCTAssertEqual(changes.map { [$0.from, $0.to] }, [["runs", "skipped"]])
        try scheme.save()
        let skipped = try text(legacy)
        XCTAssertEqual(changedLines(before, skipped).added, ["<Test", "Identifier = \"CartTests/testEmpty()\">", "</Test>"])
        XCTAssertEqual(changedLines(before, skipped).removed, [])

        // Skipping it again, or a test whose class is skipped, changes nothing.
        project = try self.project()
        scheme = project.schemes[1]
        changes = try project.setSkipped(true, id: try TestID("AppTests/CartTests/testEmpty"), in: [scheme])
        XCTAssertEqual(changes.map(\.changed), [false])
        XCTAssertFalse(scheme.isChanged)

        changes = try project.setSkipped(false, id: try TestID("AppTests/CartTests/testEmpty()"), in: [scheme])
        XCTAssertEqual(changes.map { [$0.from, $0.to] }, [["skipped", "runs"]])
        try scheme.save()
        XCTAssertEqual(try text(legacy), before)

        // A whole target: on, and the last skipped test of a target takes its list away.
        project = try self.project()
        scheme = project.schemes[1]
        XCTAssertEqual(try project.setSkipped(false, id: try TestID("AppUITests"), in: [scheme]).map { [$0.from, $0.to] }, [["disabled", "enabled"]])
        _ = try project.setSkipped(false, id: try TestID("AppTests/LoginTests/testSlowLogin()"), in: [scheme])
        try scheme.save()
        let after = try text(legacy)
        XCTAssertFalse(after.contains("SkippedTests"))
        XCTAssertFalse(after.contains("skipped = \"YES\""))
        XCTAssertEqual(try self.project().skipped().filter { $0.kind == "scheme" }, [])
        assertFails("no test target named \"Nope\"") { _ = try project.setSkipped(true, id: try TestID("Nope/A/b()"), in: [scheme]) }
    }

    // MARK: Changing a test plan

    func testPlanCoverage() throws {
        let before = try text("App.xctestplan")
        var project = try project()
        var plan = project.plans[0]
        var changes = try project.setCoverage(enabled: false, targets: nil, in: [plan])
        XCTAssertEqual(changes.map { [$0.from, $0.to] }, [["on: App", "off"]])
        try plan.save()
        XCTAssertTrue(try text("App.xctestplan").contains("    \"codeCoverage\" : false,\n"))
        XCTAssertEqual(try self.project().plans[0].targets, plan.targets)

        // A target the plan does not name yet is found in the project, and the plan's own words for that project are reused.
        project = try self.project()
        plan = project.plans[0]
        changes = try project.setCoverage(enabled: true, targets: ["App", "Settings"], in: [plan])
        XCTAssertEqual(changes[0].to, "on: App, Settings")
        try plan.save()
        let named = try text("App.xctestplan")
        let settings = [
            "        {",
            "          \"containerPath\" : \"container:App.xcodeproj\",",
            "          \"identifier\" : \"A10000000000000000000004\",",
            "          \"name\" : \"Settings\"",
            "        }",
        ].joined(separator: "\n")
        XCTAssertTrue(named.contains(settings), named)
        assertFails("no target named \"Ghost\"") { _ = try project.setCoverage(enabled: true, targets: ["Ghost"], in: [plan]) }

        // Back to the app only: the file is byte for byte what it was.
        project = try self.project()
        plan = project.plans[0]
        _ = try project.setCoverage(enabled: true, targets: ["App"], in: [plan])
        try plan.save()
        XCTAssertEqual(try text("App.xctestplan"), before)

        // A plan that said nothing says so now; on for every target is the word true.
        project = try self.project()
        let old = project.plans[1]
        changes = try project.setCoverage(enabled: true, targets: nil, in: [old])
        XCTAssertEqual(changes.map { [$0.from, $0.to] }, [["on", "on"]])
        XCTAssertTrue(changes[0].changed)
        try old.save()
        XCTAssertTrue(try text("Old.xctestplan").contains("\"codeCoverage\" : true"))
    }

    func testPlanSkipAndUnskip() throws {
        let before = try text("App.xctestplan")
        var project = try project()
        var plan = project.plans[0]
        _ = try project.setSkipped(true, id: try TestID("AppUITests/TourTests/testSwipe()"), in: [plan])
        _ = try project.setSkipped(true, id: try TestID("AppUITests"), in: [plan])
        try plan.save()
        let changed = changedLines(before, try text("App.xctestplan"))
        XCTAssertEqual(changed.added, ["\"enabled\" : false,", "\"skippedTests\" : [", "\"TourTests/testSwipe()\"", "],"])
        XCTAssertEqual(changed.removed, [])

        project = try self.project()
        plan = project.plans[0]
        _ = try project.setSkipped(false, id: try TestID("AppUITests/TourTests/testSwipe()"), in: [plan])
        _ = try project.setSkipped(false, id: try TestID("AppUITests"), in: [plan])
        try plan.save()
        XCTAssertEqual(try text("App.xctestplan"), before)

        // A test inside a skipped class is skipped by the class.
        project = try self.project()
        plan = project.plans[0]
        XCTAssertEqual(try project.setSkipped(true, id: try TestID("AppTests/LegacyTests/testOld()"), in: [plan]).map(\.changed), [false])
        assertFails("unskip that") { _ = try project.setSkipped(false, id: try TestID("AppTests/LegacyTests/testOld()"), in: [plan]) }
        XCTAssertFalse(plan.isChanged)
    }

    func testATargetThatRunsOnlySelectedTests() throws {
        let project = try project()
        let smoke = project.plans[2]
        assertFails("is the only test") { _ = try project.setSkipped(true, id: try TestID("AppUITests/SmokeTests/testLaunch()"), in: [smoke]) }
        // Letting a test run is putting it on the list; skipping takes it off.
        XCTAssertEqual(try project.setSkipped(false, id: try TestID("AppUITests/SmokeTests/testLogin()"), in: [smoke]).map { [$0.from, $0.to] }, [["skipped", "runs"]])
        XCTAssertEqual(smoke.targets[0].selected, ["SmokeTests/testLaunch()", "SmokeTests/testLogin()"])
        _ = try project.setSkipped(true, id: try TestID("AppUITests/SmokeTests/testLaunch()"), in: [smoke])
        XCTAssertEqual(smoke.targets[0], TestTarget(name: "AppUITests", selected: ["SmokeTests/testLogin()"]))
    }

    func testChangingEverySourceSkipsThoseWithoutTheTarget() throws {
        let project = try project()
        let changes = try project.setSkipped(true, id: try TestID("AppUITests/TourTests"), in: project.sources)
        // Smoke runs only selected tests and TourTests is not one of them: already skipped there.
        XCTAssertEqual(changes.map { "\($0.source) \($0.changed)" }, ["Legacy true", "App true", "Smoke false"])
    }

    // MARK: What a run measured

    private var coverageFile: String { folder.appendingPathComponent("results/coverage.json").path }

    func testCoverageReport() throws {
        let report = try CoverageReport(path: coverageFile)
        XCTAssertEqual(report.targets.map(\.name), ["App.app", "Kit.framework"])
        XCTAssertEqual(report.targets.map(\.coverage), [66, 93.16])
        XCTAssertEqual([report.coveredLines, report.executableLines], [507, 690])
        XCTAssertEqual(report.coverage, 73.48)
        XCTAssertEqual(report.targets[0].files.map(\.path), ["/Users/dev/App/App/Checkout.swift", "/Users/dev/App/App/Login.swift", "/Users/dev/App/App/Settings.swift"])
        XCTAssertEqual(try CoverageReport(path: coverageFile, relativeTo: "/Users/dev/App").targets[1].files.map(\.path), ["Kit/Dates.swift", "Kit/Money.swift"])
        XCTAssertEqual(try CoverageReport(path: coverageFile, includeTests: true).executableLines, 990)
        XCTAssertEqual(try CoverageReport(path: coverageFile, only: ["Kit"]).coverage, 93.16)
        assertFails("no coverage for target \"Nope\"") { _ = try CoverageReport(path: self.coverageFile, only: ["Nope"]) }
        assertFails("does not exist") { _ = try CoverageReport(path: self.folder.path + "/none.xcresult") }
        assertFails("neither a result bundle") { _ = try CoverageReport(path: self.folder.path + "/App.xctestplan") }
        assertFails("not a coverage report") { _ = try CoverageReport(json: Data("{}".utf8)) }
    }

    func testCoverageMinimums() throws {
        let report = try CoverageReport(path: coverageFile)
        XCTAssertEqual(try report.shortfalls(minimum: 73.48), [])
        XCTAssertEqual(try report.shortfalls(minimum: 73.49).map(\.scope), ["total"])
        let found = try report.shortfalls(minimum: 80, targetMinimums: ["Kit": 90, "App.app": 70], fileMinimum: 50)
        XCTAssertEqual(found.map { "\($0.scope) \($0.name) \($0.coverage) \($0.minimum)" },
                       ["total total 73.48 80.0", "target App.app 66.0 70.0", "file /Users/dev/App/App/Settings.swift 12.0 50.0"])
        assertFails("no coverage for target \"Nope\"") { _ = try report.shortfalls(minimum: nil, targetMinimums: ["Nope": 1]) }
        // The number compared is the one shown: 2 of 3 lines is 66.67 %.
        let thirds = try CoverageReport(json: Data(#"{"targets":[{"name":"A","files":[{"path":"/a","coveredLines":2,"executableLines":3}]}]}"#.utf8))
        XCTAssertEqual(thirds.coverage, 66.67)
        XCTAssertEqual(try thirds.shortfalls(minimum: 66.67).count, 0)
        XCTAssertEqual(try thirds.shortfalls(minimum: 66.68).count, 1)
    }

    func testResults() throws {
        let results = try TestResults(path: folder.appendingPathComponent("results/summary.json").path)
        XCTAssertEqual(results.result, "Failed")
        XCTAssertEqual([results.total, results.passed, results.failed, results.skipped, results.expectedFailures], [42, 39, 2, 1, 0])
        XCTAssertEqual(results.failures.map(\.id), ["CheckoutTests/testRefund()", "LoginTests/testExpiredSession()"])
        XCTAssertEqual(results.failures[0].target, "AppTests")
        assertFails("not a test summary") { _ = try TestResults(json: Data("{}".utf8)) }
    }

    // MARK: The repository

    func testVersionIsTheSameEverywhere() throws {
        func read(_ file: String) throws -> String {
            try String(contentsOf: Self.repository.appendingPathComponent(file), encoding: .utf8)
        }
        let version = try read("VERSION").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(version, XcodeTestsVersion.number)
        XCTAssertEqual(try read("CHANGELOG.md").components(separatedBy: "\n").first { $0.hasPrefix("## ") }?.hasPrefix("## \(version) "), true)
        XCTAssertTrue(try read("Formula/xcode-tests.rb").contains("tag: \"\(version)\""), "the formula installs another version")
    }
}
