---
name: xcode-tests
description: See and change which tests an Xcode project runs and whether it gathers code coverage, and read what a test run measured, with the `xcode-tests` command. Use when asked which tests are skipped or disabled, to skip or re-enable a test or a whole test target, to turn code coverage on or off in a scheme or a test plan, to get the coverage of a test run per target or per file from a .xcresult, to fail a pipeline when coverage is under a minimum or when a test was switched off, to list the failures of a test run, or to find out why a scheme does not work on CI (not shared, missing test plan). Use it instead of editing .xcscheme or .xctestplan files by hand and instead of parsing xccov or xcresulttool output. It does not run tests - xcodebuild does - and it does not know which test functions exist in the source code.
---

# xcode-tests

`xcode-tests` reads the schemes (`.xcscheme`) and test plans (`.xctestplan`) of a project, changes which tests run and whether coverage is gathered, and reads the result bundle (`.xcresult`) of a run.

It does not run tests. `xcodebuild test` does; this tool prepares the project before and reads the result after.

The same input always gives the same output. Paths are relative to the folder scanned.

If `xcode-tests` is not found, install it:

```sh
brew tap ezefranca/xcode-tests https://github.com/ezefranca/xcode-tests
brew trust ezefranca/xcode-tests   # Homebrew asks this once for a tap that is not its own
brew install xcode-tests
```

## Rules

- Pass `--json` and parse it.
- The folder is the last argument; left out, it is the current folder. A single `.xcodeproj` or `.xcworkspace` can be given instead.
- Pods, Carthage, `.build`, `DerivedData` and `node_modules` are skipped. `--exclude <name or path>` skips more; `--include-dependencies` skips nothing.
- Before a command that writes (`skip`, `unskip`, `coverage on`, `coverage off`), run it with `--dry-run`. After, show the person the `git diff`. Do not commit for them unless asked.
- **Never skip a test to make a failing run pass** unless the person asked for exactly that. Say which test fails and why; skipping is their decision.
- The tool writes the test id you give without checking that the test exists. Take ids from `results`, from `skipped`, or from the source code; do not guess them.

## Where the setting lives

A scheme either names test plans or says itself which tests run. This decides which file a change goes to:

```sh
xcode-tests schemes --json   # per scheme: shared, plans, missingPlans, targets, coverage (null when test plans decide)
xcode-tests plans --json     # per test plan: usedBy, targets, configurations, coverage
```

- Scheme with `plans`: the setting is in the test plan. Use `--plan <name>`.
- Scheme with no plans: the setting is in the scheme. Use `--scheme <name>`.
- `--all` changes every test plan and every scheme without one.
- When only one such place exists, no option is needed. When there are several and none is given, the command fails with exit 1 and lists them.

## Test ids

One form everywhere: `Target`, `Target/Class` or `Target/Class/test()`.

- `Target` alone is the whole test target.
- XCTest methods written in Swift end in `()`; Objective-C ones do not. `testA` and `testA()` are treated as the same test when looking for it.
- `skipped` prints ids in this form, and `skip`, `unskip` and `check --allow` take them.

## Seeing what does not run

```sh
xcode-tests skipped --json   # id, target, test, state (skipped | disabled), kind, source, file
xcode-tests targets --json   # per source: target, enabled, skipped[], selected[]
```

A target with `selected` not empty runs only those tests: every other test of that target is not running, and new tests will not run either.

## Skipping and unskipping

```sh
xcode-tests skip "AppTests/CheckoutTests/testRefund()" --plan App --dry-run --json
xcode-tests skip "AppTests/CheckoutTests/testRefund()" --plan App
xcode-tests unskip "AppTests/CheckoutTests/testRefund()" --plan App
xcode-tests skip AppUITests --scheme Legacy        # the whole target off
```

- Each change reports `from`, `to` and `changed`. Doing it twice changes nothing: `"changed": false`, exit 0.
- A test inside a skipped class is already skipped; to let it run, unskip the class.
- For a target that runs only selected tests, `skip` takes the test off the list and `unskip` puts it on.

## Code coverage

Whether a run gathers coverage:

```sh
xcode-tests coverage --json                        # per source: enabled, targets ([] = all), stated, overrides
xcode-tests coverage on --plan App                 # keeps the targets already named
xcode-tests coverage on --plan App --targets App Kit
xcode-tests coverage on --plan App --all-targets
xcode-tests coverage off --scheme Legacy
```

- A test plan that says nothing about coverage gathers it (`"enabled": true, "stated": false`).
- `overrides` lists test plan configurations that set coverage themselves; the tool does not change those.
- `--targets` in a scheme can only name targets the scheme already holds. In a test plan it can name any target of a project in the folder.
- A pipeline can also force it without changing files: `xcodebuild test -enableCodeCoverage YES`.

What a run measured:

```sh
xcodebuild test -scheme App -destination '…' -resultBundlePath out.xcresult   # the run; not this tool
xcode-tests coverage report out.xcresult --json            # coverage, coveredLines, executableLines, targets[].files[]
xcode-tests coverage report out.xcresult --files           # one row per file
xcode-tests coverage check out.xcresult --min 80           # exit 3 when under
xcode-tests coverage check out.xcresult --target-min App=75 --target-min Kit=90 --file-min 40 --json
```

- Coverage is per cent of executable lines, with two decimals; a minimum is compared with that number.
- Test bundles (`*.xctest`) are left out unless `--include-tests`. `--targets A B` counts only those targets. In a Swift package the test target has no `.xctest` in its name, so name the targets to count.
- A result bundle from a run without coverage fails with exit 1 and says how to turn it on.
- `check` JSON: `passed`, `coverage`, and `shortfalls` with `scope` (`total`, `target`, `file`), `name`, `coverage`, `minimum`.

## Results of a run

```sh
xcode-tests results out.xcresult --json   # result, total, passed, failed, skipped, expectedFailures, failures[]
```

Exit 3 when a test failed. Each failure has `target`, `id` (`Class/test()`), `name` and `message`. The id for `skip` is `target` + `/` + `id`.

## A gate for a pipeline

```sh
xcode-tests check --json                       # exit 3 when there are errors
xcode-tests check --allow-file .xcode-tests-allow --require-coverage --strict
```

| Rule | Severity | Meaning | What to do |
|---|---|---|---|
| `test-skipped` | error | A test is skipped | Fix and `unskip` it, or ask the person to add it to the allow list |
| `target-disabled` | error | A whole test target is off | `unskip <Target>`, or allow it |
| `plan-missing` | error | A scheme names a test plan that is not on disk | Restore the file, or fix the scheme in Xcode |
| `unreadable` | error | A scheme or test plan cannot be read | Fix the file; often a merge conflict left in it |
| `coverage-off` | error | With `--require-coverage`: coverage is off | `coverage on` for that source |
| `scheme-not-shared` | warning | The scheme is in one person's `xcuserdata` | In Xcode: Manage Schemes, tick Shared, commit the file |
| `plan-unused` | warning | No scheme names this test plan | Add it to a scheme, or delete it |
| `selected-only` | warning | A target runs only the tests it lists | Check that this is meant |
| `allow-not-used` | warning | An allowed id is not skipped any more | Take it off the allow list |

The allow list (`--allow a b c` or `--allow-file`, one id per line, `#` for notes) holds the tests that are known to be off. Only a person adds to it.

## What it cannot do

- Run tests, or list the tests that exist in the source code (`xcodebuild test -enumerate-tests` does).
- Change anything else in a scheme or test plan: configurations, arguments, environment, parallel runs, repetitions.
- Change the coverage of one test plan configuration.
- See what `xcodebuild` flags (`-skip-testing`, `-only-testing`, `-enableCodeCoverage`) a pipeline adds on top.

Exit codes: 0 done, 1 could not (no such folder, scheme, test plan or target; a file it cannot change safely; a result bundle without the data), 2 wrong arguments, 3 problems found (`check`, `coverage check`, `results`). Errors go to standard error as `error: …`.
