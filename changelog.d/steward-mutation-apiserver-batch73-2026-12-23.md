### Changed

- **Tests for APIServer mutation survivors (batch 73).** New tests check the `get_notebook` MCP tool and the shared content-tool defaults. The tool output agrees with its advertised schema, a missing notebook is an invalid argument, and a stored notebook that is not JSON is an execution failure. A content tool is annotated read-only only when it needs no write scope, and the type-erased tool keeps every field that it is given. No behaviour changes.
