### Changed

- **Tests: `get_assignment_version` refuses a file it cannot read.** `AssignmentVersionToolsTests` now asks for a binary file of a past version, which the tool refuses as not UTF-8 text, and for a file whose stored blob is gone, which the tool reports as missing from the blob store instead of as an empty file.
