### Changed

- **Tests for the 14 survivors of the 2026-12-22 mutation sweep (#3480).** A match job and a timed-out test now run end to end in `RunnerDaemonJobOutcomeTests`, which reads the runner's stage timings, its job events and the timed-out flag in the diagnostics. A new Core test pins how the FHIR data dictionary groups codes by system.
