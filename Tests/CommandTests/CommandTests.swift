import XCTest

/// Runs the built command against a copy of Examples and checks its output, its files and its exit codes.
final class CommandTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("xcode-tests-command-" + UUID().uuidString)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples"), to: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private struct Result {
        let code: Int32
        let out: String
        let err: String
    }

    private func run(_ arguments: String...) throws -> Result {
        try run(arguments)
    }

    private func rows(_ text: String) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]], "not a JSON list: \(text)")
    }

    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], "not a JSON object: \(text)")
    }

    /// Every file of the folder with its bytes, to see that nothing was written.
    private func snapshot() throws -> [String: Data] {
        var files: [String: Data] = [:]
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = all?.nextObject() as? URL {
            if let data = try? Data(contentsOf: url) { files[url.path] = data }
        }
        return files
    }

    func testHelpListsEveryCommandAndVersion() throws {
        let help = try run("--help")
        XCTAssertEqual(help.code, 0)
        for command in ["schemes", "plans", "targets", "skipped", "skip", "unskip", "coverage", "results", "check", "skill"] {
            XCTAssertTrue(help.out.contains("  \(command) "), command)
        }
        let coverage = try run("coverage", "--help")
        for command in ["show", "on", "off", "report", "check"] {
            XCTAssertTrue(coverage.out.contains("  \(command) "), command)
        }
        XCTAssertEqual(try run("--version").out, "0.1.0\n")
        XCTAssertTrue(try run("skill").out.hasPrefix("---\nname: xcode-tests\n"))
    }

    func testReadingIsPlainAndTheSameEveryTime() throws {
        for command in [["schemes"], ["plans"], ["targets"], ["skipped"], ["coverage"], ["coverage", "show"], ["check"],
                        ["coverage", "report", "results/coverage.json", "--files"], ["results", "results/summary.json"]] {
            for json in [[], ["--json"]] {
                let first = try run(command + json), second = try run(command + json)
                XCTAssertEqual(first.out, second.out, "\(command)")
                XCTAssertFalse(first.out.contains("\u{1B}"), "colour in \(command)")
                XCTAssertFalse(first.out.contains(folder.path), "an absolute path in \(command)")
                XCTAssertEqual(first.err, "", "\(command)")
            }
        }
        XCTAssertTrue(try run("schemes").out.hasPrefix("NAME     SHARED  CONTAINER      TESTS FROM"))
        XCTAssertEqual(try run("coverage").out, try run("coverage", "show").out)
        let schemes = try rows(try run("schemes", "--json").out)
        XCTAssertEqual(schemes.map { $0["name"] as? String }, ["App", "Legacy", "Nightly", "Scratch"])
        XCTAssertTrue(schemes[0]["coverage"] is NSNull)
        XCTAssertEqual(schemes[2]["missingPlans"] as? [String], ["Nightly.xctestplan"])
        let plans = try rows(try run("plans", "--json").out)
        XCTAssertEqual(plans.map { $0["coverageStated"] as? Bool }, [true, false, true])
        XCTAssertEqual(try rows(try run("skipped", "--json").out).count, 4)
        // The folder can be given, and so can the project.
        XCTAssertEqual(try run("schemes", folder.path).out, try run("schemes").out)
        XCTAssertEqual(try run("schemes", "App.xcodeproj").out, try run("schemes").out)
    }

    private func run(_ arguments: [String]) throws -> Result {
        let process = Process()
        process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("xcode-tests")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(code: process.terminationStatus, out: String(decoding: outData, as: UTF8.self),
                      err: String(decoding: errData, as: UTF8.self))
    }

    func testExitCodes() throws {
        XCTAssertEqual(try run("schemes").code, 0)
        // 1: could not.
        let missing = try run("schemes", "nowhere")
        XCTAssertEqual(missing.code, 1)
        XCTAssertTrue(missing.err.hasPrefix("error: "))
        XCTAssertEqual(missing.out, "")
        XCTAssertEqual(try run("skip", "AppTests/A/b()").code, 1)
        XCTAssertEqual(try run("coverage", "report", "App.xctestplan").code, 1)
        // 2: wrong arguments.
        XCTAssertEqual(try run("nope").code, 2)
        XCTAssertEqual(try run("skip").code, 2)
        XCTAssertEqual(try run("coverage", "check", "results/coverage.json").code, 2)
        XCTAssertEqual(try run("coverage", "check", "results/coverage.json", "--min", "120").code, 2)
        XCTAssertEqual(try run("coverage", "check", "results/coverage.json", "--target-min", "Kit").code, 2)
        XCTAssertEqual(try run("coverage", "on", "--targets", "App", "--all-targets").code, 2)
        // 3: problems found.
        XCTAssertEqual(try run("check").code, 3)
        XCTAssertEqual(try run("coverage", "check", "results/coverage.json", "--min", "80").code, 3)
        XCTAssertEqual(try run("results", "results/summary.json").code, 3)
        XCTAssertEqual(try run("coverage", "check", "results/coverage.json", "--min", "70", "--target-min", "Kit=90").code, 0)
    }

    func testCheckAsAGate() throws {
        let report = try object(try run("check", "--json").out)
        XCTAssertEqual(report["errors"] as? Int, 5)
        XCTAssertEqual(report["warnings"] as? Int, 3)
        try Data("# known\nAppUITests\nAppTests/LoginTests/testSlowLogin()\n\nAppTests/CheckoutTests/testRefund()\nAppTests/LegacyTests\n".utf8)
            .write(to: folder.appendingPathComponent("allowed.txt"))
        // The missing test plan is still an error.
        XCTAssertEqual(try run("check", "--allow-file", "allowed.txt").code, 3)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("Old.xctestplan"), to: folder.appendingPathComponent("Nightly.xctestplan"))
        let allowed = try run("check", "--allow-file", "allowed.txt")
        XCTAssertEqual(allowed.code, 0, allowed.out)
        XCTAssertTrue(allowed.out.hasSuffix("4 schemes, 4 test plans, 0 errors, 3 warnings\n"), allowed.out)
        XCTAssertEqual(try run("check", "--allow-file", "allowed.txt", "--strict").code, 3)
        XCTAssertEqual(try run("check", "--allow-file", "allowed.txt", "--require-coverage").code, 3)
        XCTAssertEqual(try run("check", "--allow-file", "nothing.txt").code, 1)
    }

    func testDryRunWritesNothingAndWritingChangesOneFile() throws {
        let before = try snapshot()
        let dry = try run("skip", "AppTests/CartTests/testEmpty()", "--plan", "App", "--dry-run")
        XCTAssertEqual(dry.code, 0)
        XCTAssertTrue(dry.out.hasSuffix("Dry run: nothing written\n"))
        XCTAssertEqual(try run("coverage", "off", "--all", "--dry-run", "--json").code, 0)
        XCTAssertEqual(try snapshot(), before)

        let real = try object(try run("skip", "AppTests/CartTests/testEmpty()", "--plan", "App", "--json").out)
        XCTAssertEqual(real["saved"] as? [String], ["App.xctestplan"])
        XCTAssertEqual(real["dryRun"] as? Bool, false)
        let after = try snapshot()
        XCTAssertEqual(after.filter { before[$0.key] != $0.value }.keys.map { URL(fileURLWithPath: $0).lastPathComponent }, ["App.xctestplan"])
        XCTAssertTrue(try run("skipped").out.contains("AppTests/CartTests/testEmpty()"))
        // The same again changes nothing.
        let again = try run("skip", "AppTests/CartTests/testEmpty()", "--plan", "App")
        XCTAssertTrue(again.out.hasSuffix("Nothing to change\n"))
        XCTAssertEqual(try snapshot(), after)
        XCTAssertEqual(try run("unskip", "AppTests/CartTests/testEmpty()", "--plan", "App").code, 0)
        XCTAssertEqual(try snapshot(), before)
    }

    func testCoverageOnAndOff() throws {
        // Several places say which tests run: one must be chosen.
        let unclear = try run("coverage", "off")
        XCTAssertEqual(unclear.code, 1)
        XCTAssertTrue(unclear.err.contains("choose one"))
        let scheme = try run("coverage", "on", "--scheme", "App")
        XCTAssertEqual(scheme.code, 1)
        XCTAssertTrue(scheme.err.contains("use --plan App or --plan Smoke"))

        XCTAssertEqual(try run("coverage", "on", "--plan", "Smoke").code, 0)
        XCTAssertEqual(try run("coverage", "on", "--scheme", "Scratch", "--targets", "App").code, 0)
        let rows = try rows(try run("coverage", "--json").out)
        XCTAssertEqual(rows.map { "\($0["source"]!) \($0["enabled"]!)" }, ["Legacy 1", "Scratch 1", "App 1", "Old 1", "Smoke 1"])
        XCTAssertEqual(rows[1]["targets"] as? [String], ["App"])
        XCTAssertEqual(try run("coverage", "off", "--all").code, 0)
        XCTAssertFalse(try run("coverage").out.contains("  on  "))
        let off = try run("check", "--require-coverage", "--json")
        XCTAssertEqual(try object(off.out)["errors"] as? Int, 10)
    }

    func testCoverageCheckAndResultsAsJSON() throws {
        let check = try run("coverage", "check", "results/coverage.json", "--min", "80", "--file-min", "50", "--json")
        XCTAssertEqual(check.code, 3)
        let report = try object(check.out)
        XCTAssertEqual(report["passed"] as? Bool, false)
        XCTAssertEqual(report["coverage"] as? Double, 73.48)
        XCTAssertEqual((report["shortfalls"] as? [[String: Any]])?.map { $0["scope"] as? String }, ["total", "file"])
        let kit = try run("coverage", "report", "results/coverage.json", "--targets", "Kit")
        XCTAssertTrue(kit.out.hasSuffix("Total 93.16%: 177 of 190 lines\n"), kit.out)
        let results = try object(try run("results", "results/summary.json", "--json").out)
        XCTAssertEqual(results["failed"] as? Int, 2)
        XCTAssertEqual((results["failures"] as? [[String: Any]])?.count, 2)
    }
}
