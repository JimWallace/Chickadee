### Fixed

- **A result footer with an emoji or other non-BMP character in a string is no longer dropped.** Python's `json.dumps` writes such a character as a `\u` surrogate pair (`\ud83c\udf89`), and the footer parser rejected each half, so the whole footer was dropped: the raw JSON line became the short result and the footer's `score` was ignored. The pair is now read as one character. A lone surrogate is still rejected.
