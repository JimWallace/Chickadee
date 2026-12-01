### Changed

- **Tests: `create_dataset` refuses a promote with no filename, or with a filename that is not a dataset format.** `CourseDatasetToolsTests` now promotes a support file with no `filename`, and promotes `notes.txt` with `format: "csv"`. The tool refuses each with the fix in the message, and the library gets no dataset.
