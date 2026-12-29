### Changed

- **Tests for APIServer mutation survivors (batch 88).** New tests check the per-IP limit in front of the back-channel MCP OAuth endpoints, and the writer of secret files. The limit refuses the POST after the cap with 429, `Retry-After: 60` and `Cache-Control: no-store`, lets other methods through without a count, keeps its counter apart from the login limit, uses a one-minute window, and reads `X-Forwarded-For` only when it is trusted. `loadOrCreateText` returns a stored secret without a change. No behaviour changes.
