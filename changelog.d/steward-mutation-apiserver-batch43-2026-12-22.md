### Changed

- **Tests for APIServer mutation survivors (batch 43).** New tests check the student guide cache: a hit inside the lifetime, a rebuild at the lifetime, and the eviction of the least recently used entry past the limit. New tests also check the private support folder that a personalization expression reads for a per-student dataset: no folder without a dataset, a link for each other file, a file for each slice, no write outside the folder, and the shared folder when the private folder cannot be made. No behaviour changes.
