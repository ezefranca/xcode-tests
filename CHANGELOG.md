# Changelog

## 0.1.0 — 2026-12-23

First version. A command for agents and pipelines: the same input gives the same output, byte for byte.

- `schemes`, `plans` and `targets` list the schemes and test plans of a project, which belongs to which, and their test targets.
- `skipped` lists every skipped test and every test target that is switched off, with one id form: `Target`, `Target/Class`, `Target/Class/test()`.
- `skip` and `unskip` change that, in a test plan or in a scheme that uses none.
- `coverage` shows whether tests gather code coverage; `coverage on` and `coverage off` change it, for every target or for named ones.
- `coverage report` gives the coverage a run measured, per target and per file, from its result bundle; `coverage check` exits 3 when it is under `--min`, `--target-min` or `--file-min`.
- `results` gives what a run ended with and its failures, and exits 3 when a test failed.
- `check` is a gate: it exits 3 on a skipped test or a switched-off target that is not on the allow list, on a scheme that names a missing test plan, and with `--require-coverage` on coverage that is off.
- Every command takes `--json`. The commands that write take `--dry-run`, change only the lines of the setting, and write nothing when nothing changes.
- Exit codes: 0 done, 1 could not, 2 wrong arguments, 3 problems found.
- A skill for Claude Code in `skills/xcode-tests`; `xcode-tests skill` prints it.
- Installs with Homebrew (the repository is its own tap) or `make install`.
