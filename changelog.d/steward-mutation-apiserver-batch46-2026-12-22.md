### Changed

- **Tests for APIServer mutation survivors (batch 46).** New tests check the tracked database configuration: the key, label and text of each field, a label in a sentence, no change for a value that was not tracked, and the audit record of two changes. New tests also check the sweep lease: a lease is free at the moment it expires, a first claim stores its expiry one lifetime ahead, a first claim that loses the insert race reads the winner's row, and a failed insert with no row throws. No behaviour changes.
