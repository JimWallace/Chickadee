### Changed

- **Tests for APIServer mutation survivors (batch 72).** New tests check the full OAuth discovery documents of the MCP server, field by field, and the admin MCP transport. The admin endpoint refuses a request without a principal and a DELETE request, gives the dispatcher the principal's own scopes, and audits each tool call with the token subject and the agent name. No behaviour changes.
