### Changed

- **Tests for APIServer mutation survivors (batch 34).** New tests check the lab times from UW's Schedule of Classes. A read of one group set does not remove or change the times of another set. Each meeting keeps its place from the page. A read that succeeds clears the last failure. A section that is no longer listed clears the class number and the times of its group. A failure is recorded on its own set only, with its own reason. The daily refresh does not read an archived course or a course with no term. No behaviour changes.
