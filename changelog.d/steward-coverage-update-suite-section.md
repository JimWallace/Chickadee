### Changed

- **Tests: `update_suite` moves a script into a suite section and out again.** `UpdateSuiteToolTests` now sets a script's `sectionID` to a section and then clears another script's section with an empty `sectionID`, and reads the saved manifest after each edit.
