### Changed

- **Tests for APIServer mutation survivors (batch 135).** New tests check the assignment version snapshot and its blob store. The snapshot digest and the stored file map do not depend on dictionary order, and a renamed file changes the digest. A missing starter notebook gives a snapshot with no notebook. The blob root is under `versions/blobs/` with or without a trailing slash. Garbage collection deletes a blob exactly at the end of the grace window, and deletes a stray temp file. No product code changed.
