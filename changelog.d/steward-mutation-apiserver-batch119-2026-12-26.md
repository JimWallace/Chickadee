### Changed

- **Tests for APIServer mutation survivors (batch 119).** New tests check the session reaper and the submission retention counts. The reaper keeps a session for eight days by default, keeps a session that is exactly at the cutoff, and uses the age and time that its caller gives. The retention count includes only the courses that the caller names, gives an empty result for a course with no test setups, and a course becomes eligible for deletion exactly the retention days after it was archived. No behaviour changes.
