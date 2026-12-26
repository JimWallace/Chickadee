### Fixed

- **The important dates parser no longer stops the server on a date line with no colon.** `extractICSDate` read the value after the colon. A line that started with the key but had no colon (for example a `DTSTART;TZID=...` line that the feed folded before its colon) stepped past the end of the string, and the process trapped. The parser now skips such a line and reads the next one.
