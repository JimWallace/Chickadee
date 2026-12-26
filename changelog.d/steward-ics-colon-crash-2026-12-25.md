### Fixed

- **The important dates parser no longer stops the server on a date line with no colon** (for example a `DTSTART;TZID=...` line that the feed folds before its colon). The parser skips that line; it does not unfold it, so it does not read the date of that line.
