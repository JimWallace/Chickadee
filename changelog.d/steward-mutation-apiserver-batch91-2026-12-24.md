### Changed

- **Tests for APIServer mutation survivors (batch 91).** New tests check the shared MCP tools/call and tools/list code through a stub surface. A successful call runs the admit, before, tool, after and finish steps in that order, a refused admission runs no later step, and a missing scope, an unknown tool or a call with no name runs no step. A tool error is a result with `isError: true`, any other error is an internal error that is logged, and `finish` gets the outcome of each. Each tool error maps to its own audit outcome. No behaviour changes.
