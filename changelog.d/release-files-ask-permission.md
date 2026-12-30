### Changed

- **A Claude Code session can prepare a minor release, with the maintainer's permission.** The project settings now ask before a session edits `VERSION`, `ChickadeeVersion.swift` or `CHANGELOG.md`, or runs `scripts/assemble-release.sh`. They refused the three edits before, and let the script run without a prompt.
