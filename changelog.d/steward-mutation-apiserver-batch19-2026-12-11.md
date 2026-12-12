### Changed

- **Tests for APIServer mutation survivors (batch 19).** New tests pin that get_validation_result prefers the linked validation run over a newer one and never follows a link to a student submission, that list_reflections sorts its students by handle, that each assignment keeps its own AI-feedback rows and handles, that the one-by-one row fallback never returns the row of another student, that a feedback subject says whether the student has a submission, and that a notebook upload is read by its uploaded file name. No behaviour changes.
