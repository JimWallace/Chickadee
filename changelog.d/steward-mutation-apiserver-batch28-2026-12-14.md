### Changed

- **Tests for APIServer mutation survivors (batch 28).** New tests pin the course access gates. A TA or an instructor of a course is staff there, and staff of a different course is not. The submission staff gate uses the course of the submission's own test setup. An instructor of a live course is staff anywhere. The visible course list holds only the caller's own enrollments. Only another instructor of the same course stops the removal of the last instructor. Only an enrollment of the same user in the same course makes the enrollment request a no-op. No behaviour changes.
