### Changed

- **Mutation batch 148: the course achievement evaluator.** New tests in `CourseAchievementsTests` pin what the evaluator reads: a target counts only the assignments it names, an assignment of another course and the badge of another student count for nothing, a stored award stops a grant only when it is the student's own course-level award in this course, the staff Recompute reads each student's own rows and the visibility at its `now`, a row that another write stored first is skipped without a warning, and course deletion keeps assignment-level rows. No product code changed.
