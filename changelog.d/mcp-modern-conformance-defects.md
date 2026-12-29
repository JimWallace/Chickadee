### Fixed

- **The MCP server follows three 2026-07-28 transport rules that the official conformance suite checks.** A request whose `MCP-Protocol-Version` header disagrees with its `_meta` version gets HeaderMismatch (-32020), even when the body names an unknown version; it got -32022. A modern `initialize` or `ping` gets HTTP 404 and -32601, because that revision removed both, and a 2025-11-25 client still reaches them. A refused `resources/read` names the requested URI in `error.data.uri`.
