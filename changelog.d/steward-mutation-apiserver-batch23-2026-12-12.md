### Changed

- **Tests for APIServer mutation survivors (batch 23).** New tests pin that the submission gate reads a setup row that its caller holds only when the row has the same ID, and reads the database for any other ID. They also pin that `LectureNotebookService.setupIDs` returns the lecture setups of one course only. No behaviour changes.
