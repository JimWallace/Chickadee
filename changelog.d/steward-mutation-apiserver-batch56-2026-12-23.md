### Changed

- **Tests for APIServer mutation survivors (batch 56).** New tests check `MCPEnumProse` and the `ValidationVariant` row. The MCP enum parser accepts a wire token only when it matches a case exactly: it does not fold case, trim spaces or read an empty string as absent, and an optional argument that is present but wrong is refused with the same message. A new variant row keeps the values it was given and starts pending, and its verdict words stay "pending", "passed" and "failed". No behaviour changes.
