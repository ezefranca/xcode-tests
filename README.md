<p align="center">
  <img src="assets/logo.svg" width="96" height="96" alt="xcode-tests logo">
</p>

<h1 align="center">xcode-tests</h1>

<p align="center">
  Lets agents and pipelines see and change which tests an Xcode project runs, turn code coverage on and off, and check what a run measured.
</p>

<p align="center">
  <a href="https://github.com/ezefranca/xcode-tests/actions/workflows/ci.yml"><img src="https://github.com/ezefranca/xcode-tests/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status"></a>
  <a href="https://github.com/ezefranca/xcode-tests/tags"><img src="https://img.shields.io/github/v/tag/ezefranca/xcode-tests?label=version" alt="Latest version"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-blue" alt="macOS 13 or later">
  <img src="https://img.shields.io/badge/Swift-5.10%2B-orange" alt="Swift 5.10 or later">
  <img src="https://img.shields.io/badge/install-Homebrew-yellow" alt="Installs with Homebrew">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT license"></a>
</p>

---

<p align="center">
  <img src="assets/demo.gif" width="885" alt="xcode-tests listing schemes and skipped tests, letting a skipped test run again, turning coverage on in a test plan, and failing a coverage check with exit code 3">
</p>

## What it is, and what it is not

Which tests run, and whether they gather code coverage, is decided in Xcode's scheme editor and test plan editor, and stored in `.xcscheme` and `.xctestplan` files. What a run measured is in a `.xcresult` bundle that Xcode shows in its Report navigator.

`xcode-tests` gives all of that to a command:

- **Before a run:** which schemes and test plans exist, which tests are skipped, whether coverage is on. It can skip a test or let it run again, and turn coverage on or off.
- **After a run:** the coverage per target and per file, the failures, and an exit code a pipeline can stop on.

> [!IMPORTANT]
> **It does not run tests.** `xcodebuild test` does. `xcode-tests` changes the project before the run and reads the result bundle after it; for coverage and results it calls Apple's own `xccov` and `xcresulttool` and gives their answer in one consistent shape.

- **Deterministic.** The same input gives the same output, byte for byte: sorted, no colour, no symbols, paths relative to the folder scanned.
- **Made for agents.** Every command takes `--json`, and exit codes say what happened.
- **A gate for pipelines.** `check` exits 3 when a test was switched off and is not on the allow list; `coverage check` exits 3 under a minimum.
- **Safe to try.** The commands that write take `--dry-run`, change only the lines of the setting, and write nothing when nothing changes.

## Install

**Homebrew** (this repository is its own tap):

```sh
brew tap ezefranca/xcode-tests https://github.com/ezefranca/xcode-tests
brew trust ezefranca/xcode-tests   # Homebrew asks this once for a tap that is not its own
brew install xcode-tests
```

**From source:**

```sh
make install                      # to /usr/local/bin
make install PREFIX=$HOME/.local  # somewhere else
```

**As a Swift package**, to do the same from your own code:

```swift
.package(url: "https://github.com/ezefranca/xcode-tests.git", from: "0.1.0")
// then depend on the product "XcodeTestsCore"
```

Needs macOS 13 or later, and Xcode 15.3 or later to build. `coverage report`, `coverage check` and `results` need Xcode 16 or later when they read a `.xcresult`.

## For agents

`skills/xcode-tests/SKILL.md` is a skill for Claude Code: when to use the tool, where each setting lives, what each rule of `check` means and what to do about it, and what the tool cannot do.

```sh
make install-skill     # copies it to ~/.claude/skills/xcode-tests
xcode-tests skill      # prints it, from a Homebrew install too
```

| Exit code | Meaning |
|---|---|
| 0 | Done |
| 1 | Could not: no such folder, scheme, test plan or target; a file it cannot change safely; a result bundle without the data |
| 2 | Wrong arguments |
| 3 | Problems found by `check`, `coverage check` or `results` |

Errors go to standard error as `error: …`.

## Commands

`[folder]` is the folder that holds the project, or one `.xcodeproj` or `.xcworkspace`. Left out, it is the current folder. Every command takes `--json`.

| Command | What it does |
|---|---|
| `schemes [folder]` | Every scheme: whether it is shared, and whether its tests come from test plans or from the scheme itself |
| `plans [folder]` | Every test plan: the schemes that use it, its targets, its configurations, its coverage |
| `targets [folder]` | The test targets of every test plan and of every scheme that uses none |
| `skipped [folder]` | Every skipped test and every test target that is switched off |
| `skip <id> [folder]` | Skips a test, or switches a whole test target off |
| `unskip <id> [folder]` | Lets it run again |
| `coverage [folder]` | Whether tests gather code coverage, and for which targets |
| `coverage on [folder]` | Turns it on; `--targets A B` for those targets only, `--all-targets` for every target |
| `coverage off [folder]` | Turns it off |
| `coverage report <result>` | The coverage a run measured, per target; `--files` per file |
| `coverage check <result>` | Exits 3 when it is under `--min`, `--target-min Name=80` or `--file-min` |
| `results <result>` | What a run ended with, and its failures; exits 3 when a test failed |
| `check [folder]` | The gate: exits 3 when there are errors |
| `skill` | Prints the agent skill |

`<id>` is `Target`, `Target/Class` or `Target/Class/test()`: what `skipped` prints.

`<result>` is a `.xcresult`, or a `.json` file holding what `xcrun xccov view --report --json` (for coverage) or `xcrun xcresulttool get test-results summary` (for results) printed.

Options:

- The commands that write (`skip`, `unskip`, `coverage on`, `coverage off`) take `--plan <name>`, `--scheme <name>` or `--all`, and `--dry-run`. When only one place says which tests run, none of them is needed.
- The commands that scan skip `Pods`, `Carthage`, `.build`, `DerivedData` and `node_modules`. `--exclude <name or path>` skips more; `--include-dependencies` skips none of them.
- `coverage report` and `coverage check` leave out the test bundles (`*.xctest`) unless `--include-tests`; `--targets A B` counts only those.
- `check --allow <id…>` and `check --allow-file <file>`: tests that may stay skipped. `--require-coverage`: coverage must be on. `--strict`: exit 3 for warnings too.

### Where a setting lives

A scheme either names test plans or says itself which tests run. `xcode-tests` calls each of those places a source, and a change goes to one of them:

```console
$ xcode-tests schemes Examples
NAME     SHARED  CONTAINER      TESTS FROM                          TARGETS  COVERAGE
App      yes     App.xcodeproj  plan: App, Smoke                    2        in plan
Legacy   yes     App.xcodeproj  scheme                              2        on: App
Nightly  yes     App.xcodeproj  plan: Nightly.xctestplan (missing)  0        in plan
Scratch  no      App.xcodeproj  scheme                              1        off
```

Asking for `--scheme App` here fails and says to use `--plan App` or `--plan Smoke`.

### What `check` finds

| Rule | Severity | Meaning |
|---|---|---|
| `test-skipped` | error | A test is skipped and is not on the allow list |
| `target-disabled` | error | A whole test target is switched off and is not on the allow list |
| `plan-missing` | error | A scheme names a test plan that is not there |
| `unreadable` | error | A scheme or a test plan cannot be read |
| `coverage-off` | error | With `--require-coverage`: coverage is off where tests run from |
| `scheme-not-shared` | warning | A scheme kept in one person's `xcuserdata`, which a pipeline does not get |
| `plan-unused` | warning | A test plan no scheme names |
| `selected-only` | warning | A target that runs only the tests it lists, so new tests do not run |
| `allow-not-used` | warning | An allowed id that nothing skips any more |

### In a pipeline

```sh
# Fail when someone, or some agent, switched a test off without saying so.
xcode-tests check --allow-file .xcode-tests-allow --require-coverage

xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 17' -resultBundlePath out.xcresult

# Fail under 80 % for the app, and under 40 % for any single file.
xcode-tests coverage check out.xcresult --targets App --min 80 --file-min 40
```

`.xcode-tests-allow` holds one id per line; lines that start with `#` are notes.

### JSON

```console
$ xcode-tests skip "AppTests/CartTests/testEmpty()" Examples --plan App --dry-run --json
{
  "changes" : [
    {
      "changed" : true,
      "file" : "App.xctestplan",
      "from" : "runs",
      "item" : "AppTests/CartTests/testEmpty()",
      "kind" : "plan",
      "source" : "App",
      "to" : "skipped"
    }
  ],
  "dryRun" : true,
  "saved" : [

  ]
}
```

`Examples` is a made-up project with problems in it, to try the commands on. It is not a project Xcode can build. `Examples/results` holds made-up output of Apple's tools, so `coverage report`, `coverage check` and `results` can be tried without a test run.

## How it works

- **Schemes** are read with an XML parser from `xcshareddata/xcschemes` (shared) and `xcuserdata/…/xcschemes` (not shared) of every project, workspace and Swift package under the folder. They are changed as text: only the lines of the attribute or of the list of tests are replaced, added or cut, so the rest of the file keeps the layout Xcode gave it. The result is parsed again before it is written; if it does not say what was asked, nothing is written.
- **Test plans** are JSON, read and written with the same serializer and key order Xcode uses, so a plan saved by Xcode changes only in the lines of the setting.
- **Coverage on** in a scheme is `codeCoverageEnabled = "YES"`, with `onlyGenerateCoverageForSpecifiedTargets` and a list of targets when targets are named. In a test plan it is `"codeCoverage"` in the default options: `false`, `true`, or a list of targets. A test plan that does not have the key gathers coverage; this was checked by running `xcodebuild test` on Xcode 26.6 with the key absent, `true` and `false`.
- **Coverage measured** is the line coverage `xcrun xccov view --report --json` gives for the result bundle, added up over the targets that count. Minimums are compared with the number shown, which has two decimals.
- **Results** are what `xcrun xcresulttool get test-results summary` gives.

## Limits

- It does not know which tests exist. `skip` writes the id it is given; a misspelt id skips nothing, and Xcode does not complain. `xcodebuild test -enumerate-tests` lists the tests that exist.
- It sees what the files say, not what a pipeline adds with `-skip-testing`, `-only-testing` or `-enableCodeCoverage`.
- A test plan configuration that sets coverage itself is shown, and counted by `check --require-coverage`, but not changed.
- A test plan that was not saved by Xcode, with another indentation or key order, is rewritten in Xcode's layout the first time it is changed.
- In a scheme, turning coverage off and on again can move the attribute to the place current Xcode puts it; in schemes saved by older Xcode that is another line.
- In a scheme, `--targets` can only name targets the scheme already holds. In a test plan, a target of a project the plan does not mention yet cannot be named.
- A test plan that lists tests in a form other than plain ids is read as far as it is understood, and not changed.
- In a Swift package the test target is not called `*.xctest`, so `coverage report` counts it unless `--targets` names what to count.
- Skips made in code (`XCTSkip`, `.disabled`) are not in these files; `results` counts them after a run.

## Development

```sh
swift build
swift test
make demo      # draws assets/demo.gif again from the command's real output
```

- `Sources/XcodeTestsCore` reads, checks and edits; `Sources/xcode-tests/main.swift` is the command.
- `Tests/XcodeTestsCoreTests` checks reading, every kind of edit and that undoing one gives back the same bytes, on a copy of `Examples`. `Tests/CommandTests` runs the built command and checks arguments, output, exit codes and that `--dry-run` writes nothing.
- GitHub Actions runs both on every push, then runs this package's own core tests with `xcodebuild` and reads the real result bundle back with `results`, `coverage report` and `coverage check`.
- The version lives in `VERSION`, `XcodeTestsVersion.number`, the formula's tag and the top entry of `CHANGELOG.md`; a test fails if they disagree.

## The family

Tools of the same shape, one for each thing Xcode keeps behind its windows: a native binary, `--json` on every command, and a skill for agents.

- [xcode-frameworks](https://github.com/ezefranca/xcode-frameworks) reads and sets how an Xcode project links and embeds its frameworks.
- [xcode-permissions](https://github.com/ezefranca/xcode-permissions) reads, checks and sets the permissions an Xcode project declares.
- [xcode-tools](https://github.com/ezefranca/xcode-tools) reaches what Xcode shows only in its windows.
- [xcode-instruments](https://github.com/ezefranca/xcode-instruments) records Instruments traces and reads them as numbers.
- [xcode-assets](https://github.com/ezefranca/xcode-assets) finds the assets of an Xcode project that nothing uses, and eight other asset problems.

## License

MIT. See [LICENSE](LICENSE).
