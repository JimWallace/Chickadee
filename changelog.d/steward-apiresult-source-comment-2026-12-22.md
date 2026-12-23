### Changed

- **Correct doc comment on the result source.** The comment on `APIResult.source` said the value is nil on old rows. The `results.source` column is NOT NULL since v0.1.0, so the comment now says that. No behaviour changes.
