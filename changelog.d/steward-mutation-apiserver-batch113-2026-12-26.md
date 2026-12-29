### Changed

- **Tests for APIServer mutation survivors (batch 113).** New tests check the wardrobe grant fingerprints and the best-so-far write. A student who is already in a full fingerprint map does not clear it, the default capacity keeps many students, and the application keeps one map for all requests. A best-so-far row for a deleted student is dropped without an error, and an equal run time or attempt count does not move a lower-wins class record. No behaviour changes.
