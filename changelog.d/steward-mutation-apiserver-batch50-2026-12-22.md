### Changed

- **Tests for APIServer mutation survivors (batch 50).** New tests check the `activity.noMetric` and `starter.didNotRun` authoring checks. Each finding is a warning about the assignment, with the activity name or the reason in its message and a suggested fix. `activity.noMetric` stays quiet for an activity that does not rank on a leaderboard, for a run with no outcomes, and for a run in which one test reports a metric. No behaviour changes.
