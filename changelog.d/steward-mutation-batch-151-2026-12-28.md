### Changed

- **Mutation batch 151: the JSON-RPC framing types of the MCP endpoint.** New tests in `MCPCodecTests` pin that a request keeps its `params`, that a response echoes a string, number or null `id` in its own JSON type, the code and message of each standard JSON-RPC error, the code, message and data of the header mismatch, unsupported protocol version and insufficient scope errors, and the code of a missing client capability, and that the `text` of a tool result is compact JSON. No product code changed.
