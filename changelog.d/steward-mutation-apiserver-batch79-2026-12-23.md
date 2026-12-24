### Changed

- **Tests for APIServer mutation survivors (batch 79).** New tests check the admin metrics-card cache and the storage-usage cache. A call with no time is a call at the current time, the application keeps one cache of each kind with a 60-second TTL, and a cache assigned to the application replaces it. No behaviour changes.
