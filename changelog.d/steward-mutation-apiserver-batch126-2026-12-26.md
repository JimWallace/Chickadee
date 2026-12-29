### Changed

- **Tests for APIServer mutation survivors (batch 126).** New tests check the editor isolation middleware and the LMS grade-push fan-out. A grading worker requested with its `?v=` cache-buster gets COEP, and a path that only starts like `/jupyterlite` does not. A new result queues its student for the LTI AGS push, and a class-goal bonus that freezes at the deadline queues the class for the AGS push. No behaviour changes.
