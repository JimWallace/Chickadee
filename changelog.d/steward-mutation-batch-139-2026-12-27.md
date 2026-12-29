### Changed

- **Tests for APIServer mutation survivors (batch 139).** New tests check the course clone service. A clone copies the fields of a content item, the order of each section, and gives an assignment with no order its place in the list. A lecture notebook gets its own copy of its setup in the new course. When the clone fails after it copied a lecture setup, it removes the copied files. No product code changed.
