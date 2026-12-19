### Added

- **The MCP server is tested by outside implementations.** APITests now drives the live `/mcp` endpoint with the official Swift MCP SDK's client and runs the official MCP conformance suite against it, at both protocol eras, with an expected-failures baseline for each. The server keeps its own implementation; `docs/mcp-swift-sdk.md` records why and when to decide again.
