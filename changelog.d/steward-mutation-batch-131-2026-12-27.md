### Changed

- **Tests for APIServer mutation survivors (batch 131).** New tests check the periodic sweep monitor and the audit logger. The sweep lease lasts twice the clamped interval with a two-minute floor, the loop ticks again after the interval, a stopped monitor starts again, and the shutdown hook waits for the running sweep. A new `AuditLoggerTests` suite reads back each column of an audit row, the actor and username overrides, the course scope, both failure paths, the metadata merge, and the keys of the dataset and assignment helpers. No behaviour changes.
