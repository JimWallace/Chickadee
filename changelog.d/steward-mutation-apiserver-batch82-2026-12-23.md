### Changed

- **Tests for APIServer mutation survivors (batch 82).** New tests check the session driver that skips a write for an unchanged session, and the boot guard that refuses a legacy migration namespace. The driver returns the session id that the wrapped driver gives on create and on a write, and it sends a delete to the wrapped driver. The guard counts every legacy row, names the smallest legacy name as its example, and passes on a database that has no migration table. No behaviour changes.
