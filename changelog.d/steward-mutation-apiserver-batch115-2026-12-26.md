### Changed

- **Tests for APIServer mutation survivors (batch 115).** New tests check the MCP bearer verification and the MCP OAuth reaper. A request with no token gets a challenge that names no error, a token for another resource gets an `invalid_token` challenge, and a gate with no token authority fails as a server error. The reaper deletes a consumed authorization code or consent request before it expires, sweeps hourly and logs when a sweep is complete. No behaviour changes.
