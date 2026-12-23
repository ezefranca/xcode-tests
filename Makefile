PREFIX ?= /usr/local
SKILLS ?= $(HOME)/.claude/skills

.PHONY: build test install install-skill demo

build:
	swift build -c release

test:
	swift test

# Without Homebrew: make install, or make install PREFIX=$$HOME/.local
install: build
	install -d "$(PREFIX)/bin" "$(PREFIX)/share/xcode-tests/skills/xcode-tests"
	install "$$(swift build -c release --show-bin-path)/xcode-tests" "$(PREFIX)/bin/xcode-tests"
	install -m 644 skills/xcode-tests/SKILL.md "$(PREFIX)/share/xcode-tests/skills/xcode-tests/SKILL.md"

# Gives Claude Code the skill, for every project of this user.
install-skill:
	install -d "$(SKILLS)/xcode-tests"
	install -m 644 skills/xcode-tests/SKILL.md "$(SKILLS)/xcode-tests/SKILL.md"

# Draws assets/demo.gif again from what the command prints for Examples.
demo: build
	swift assets/demo.swift "$$(swift build -c release --show-bin-path)" Examples assets/demo.gif
