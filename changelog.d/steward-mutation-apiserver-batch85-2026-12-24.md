### Changed

- **Tests for APIServer mutation survivors (batch 85).** New tests check the LTI launch failures and the AGS score body. Each launch failure has its HTTP status, two failures share an error sentence only when their advice is the same, and the log line names the rule and its detail. A graded score is complete, and a graded or a clearing score names the student and carries the time it was given, with fractional seconds. No behaviour changes.
