### Changed

- **Tests for APIServer mutation survivors (batch 49).** New tests check which files of a student working copy the editor drive protects. The protected set of a setup is its delivered files; a setup that does not exist or does not decode protects nothing. The path rule ignores case on both sides, matches only whole path segments, and protects a path below a submission record. No behaviour changes.
