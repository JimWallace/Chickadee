# The official Swift MCP SDK: tested against, not adopted

**Status:** decided 2026-12-18. The server keeps its own MCP implementation.
The official SDK ([modelcontextprotocol/swift-sdk](https://github.com/modelcontextprotocol/swift-sdk),
1.0.0) is a test-only dependency of `APITests`, used as a second
implementation to check ours against. Revisit when one of the triggers
below fires.

## What the SDK would replace

The MCP code is about 24,000 lines. Most of it stays whatever the server is
built on:

| Part | Lines | With the SDK |
|---|---|---|
| The tools (`MCP/Tools`, `MCP/Admin/Tools`) | ~15,000 | Stay. They are Chickadee's domain logic. |
| The OAuth 2.1 authorization server (`MCP/OAuth`, `MCP/Auth`) | ~1,600 | Stay. The SDK's OAuth support is for a client; Chickadee is the authorization server. |
| The student-data wall, scopes, the derived prose (`MCP/Protocol/*Prose.swift`) | — | Stay. |
| JSON-RPC, era resolution, dispatch, the HTTP transport (`JSONRPC.swift`, `MCPDispatcher`, `MCPTransport`, `MCPModernTransport`, `InitializeTypes`) | ~2,000–3,000 | Replaced. |

The saving is the last row: code that is written, tested and in production.

## Why not now

- **The handshake era would become stateful.** The SDK serves a 2025-11-25
  client through `StatefulHTTPServerTransport`, with one `Server` per session.
  Its documentation does not say where that state lives, and the design points
  to process memory. Chickadee serves both eras without session state
  (`MCPRoutes.swift`). Each blue-green deploy (`docs/zero-downtime-deploy.md`)
  would drop every open legacy session, and a second replica would need sticky
  routing. The SDK's `StatelessHTTPServerTransport` matches our model, but it
  serves only 2026-07-28.
- **The tool layer would be rebuilt as an adapter.** `MCPTool` keeps the
  content and admin surfaces apart at compile time, with typed scopes and a
  typed context. The SDK hands a handler the HTTP request and leaves the
  principal to a closure. An adapter could keep our guarantees, and most of
  today's dispatch code would survive inside it.
- **A new seam with Vapor.** The SDK's HTTP transports open no sockets; each
  Vapor request is converted to the SDK's `HTTPRequest` and back.

Platforms are not a reason either way: the SDK needs Swift 6.2.3 and macOS 15,
and Chickadee is on Swift 6.4 and macOS 27. It builds on Linux.

## What we do instead

Two outside implementations test the hand-written server, over real HTTP,
against a live app (`Tests/APITests/MCP/LiveMCPServer.swift`):

- **`MCPSwiftSDKInteropTests`** drives the SDK's `Client` at both eras:
  connect, `server/discover`, every page of `tools/list`, a tool call, an
  unknown tool and a refused token. A schema or result the SDK cannot decode
  fails here.
- **`MCPConformanceSuiteTests`** runs the official conformance suite
  (`Tools/mcp-conformance`, pinned) at 2025-11-25 and at 2026-07-28. Each
  revision has an expected-failures baseline. The run fails on a new failure
  and on a listed failure that now passes. `Tools/mcp-conformance/README.md`
  says what the baselines hold and how to change them.

## When to decide again

Revisit adoption when any of these happens:

1. **Chickadee can drop 2025-11-25 clients.** The SDK's stateless transport
   then matches the server's model, and the first objection is gone. The
   conformance suite's 2025-11-25 run and the connector traffic in
   `query_logs` show which clients still use the handshake.
2. **We decide to build Tasks or Skills over MCP** (the optional tier in
   [#1218](https://github.com/jimwallace/chickadee/issues/1218)). The SDK ships
   both, and building them by hand would be the larger cost.
3. **The next specification revision** (expected 2027-03-30) needs more work
   by hand than an adapter would. The SDK commits to supporting a new revision
   on its release day. Run the conformance suite at the new revision first:
   the size of its new-failure list is the estimate.

Until then, a Dependabot bump of the SDK or of the conformance package runs
both suites, which is how a protocol change in either shows up.
