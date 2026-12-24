### Changed

- **Tests for APIServer mutation survivors (batch 70).** New tests check that `set_time_limit` refuses an account that is a student in the course, also when it is staff in another course, and that the tool is declared an idempotent write that destroys nothing. A new test checks that `list_courses` returns every enrolled course with its own name, and that a read-only grant may call it. No behaviour changes.
