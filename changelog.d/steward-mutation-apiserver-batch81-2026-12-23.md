### Changed

- **Tests for APIServer mutation survivors (batch 81).** New tests check the class-record recompute queue and the dataset materialization cache. Sequential calls each run their work before `run` returns, a call that arrives while a run is queued joins that run and returns after it, and a call that arrives after the queued run starts waits for it. A cache record is current only for its own user, setup and fingerprint, a later record replaces it, and the application keeps one cache that an assigned cache replaces. No behaviour changes.
