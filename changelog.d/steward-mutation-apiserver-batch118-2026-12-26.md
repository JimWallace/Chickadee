### Changed

- **Tests for APIServer mutation survivors (batch 118).** New tests check the course purge and the assignment delete. The course purge removes the course awards of the course and keeps the awards and the enrollments of another course. The assignment delete returns no path for an empty notebook path, and it keeps the material that is attached to another assignment. No behaviour changes.
