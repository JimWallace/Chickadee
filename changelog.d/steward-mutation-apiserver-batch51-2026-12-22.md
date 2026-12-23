### Changed

- **Tests for APIServer mutation survivors (batch 51).** New tests check the `points.zeroPoints` and `points.noGradedTest` authoring checks. A zero-point test is reported with its consequence and a suggested fix. A suite where every test is worth 0 points is reported once, as an assignment-level warning with a fix. An empty suite, or a suite with one graded test, is not reported. No behaviour changes.
