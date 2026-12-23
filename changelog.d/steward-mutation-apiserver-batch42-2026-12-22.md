### Changed

- **Tests for APIServer mutation survivors (batch 42).** New tests check the MCP execution time-limit range and the assignment type change. The range is pinned at 1 to 600 seconds, its text is "1–600", and each per-test override field is an integer. A type change records the previous and the new type and the door it came through, records "none" for a row that stores no type, and writes no audit record when the type does not change. No behaviour changes.
