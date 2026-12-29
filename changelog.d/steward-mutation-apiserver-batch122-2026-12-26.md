### Changed

- **Tests for APIServer mutation survivors (batch 122).** New tests check the course roster and the shared roster changes. The student set and the batched student map of a course hold only that course. An instructor's removal deletes only the named student's row in that course and records the student and the course. The last instructor cannot remove themself, and may choose the instructor role again without a refusal. A role change and a staff invite record the course, the new role and, for an invite, the door that made it. No behaviour changes.
