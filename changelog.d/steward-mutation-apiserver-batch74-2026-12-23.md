### Changed

- **Tests for APIServer mutation survivors (batch 74).** New tests check the personalization seed store and the version-capture scope. A pair that has a seed costs one read and no INSERT. An INSERT that fails with no winner to read back throws and stores nothing. A seed is 64 hex characters, and each byte is drawn on its own. The capture scope keeps one entry per setup, still registers a setup whose baseline fails and logs that failure, and snapshots every registered setup with the caller's actor. No behaviour changes.
