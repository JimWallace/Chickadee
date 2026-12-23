### Changed

- **Tests for APIServer mutation survivors (batch 47).** New tests pin how the MCP server reads the per-request `_meta` of the modern protocol: the spec key names, and that a protocol version or client info of the wrong JSON type reads as absent. A test also pins the order, the text and the fix of the `personalization.expressionError` authoring finding. No behaviour changes.
