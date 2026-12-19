### Changed

- **Tests for APIServer mutation survivors (batch 29).** New tests pin the side effects of a stored result. The ingest effects give the worker's match reports to the round robin only for a build that passed. A leaderboard write that fails at ingest schedules a repair of that board, and a write that lands schedules none. A validation variant result changes only its own variant row. No behaviour changes.
