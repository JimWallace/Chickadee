### Fixed

- **The nightly steward no longer stops at once on some nights.** Its procedure told it to load the `steward` skill, and a built-in Claude Code skill with the same name, which starts only from a typed command, answered instead. The run then ended after a few seconds (2026-11-26 and 2026-11-30). The procedure now reads `.claude/skills/steward/SKILL.md` by path and says not to call `/steward`.
