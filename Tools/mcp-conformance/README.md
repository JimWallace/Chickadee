# MCP conformance suite

The official MCP conformance suite (`@modelcontextprotocol/conformance`),
pinned by `package.json` and `package-lock.json`. `MCPConformanceSuiteTests`
(`Tests/APITests/MCP/`) runs it as a client against a live `/mcp` endpoint,
once at each protocol revision the server speaks: 2025-11-25 and 2026-07-28.
Why the server is tested this way, and not built on the official SDK, is in
[docs/mcp-swift-sdk.md](../../docs/mcp-swift-sdk.md).

## Running it

The api-tests CI job installs the package before it runs APITests. To run it
locally, install it and run the suite:

```sh
npm ci --prefix Tools/mcp-conformance
swift test --filter MCPConformanceSuiteTests
```

Without the install, the suite's trait skips it.

The test app requires a bearer token, and the CLI cannot send one, so the
test adds the token in a test-only middleware in front of the real bearer
check (`LiveMCPServer.swift`). The host and origin allowlists name the exact
loopback address, as production names its own host.

## The baselines

Each revision has a baseline of failures that are expected:
`expected-failures-2025-11-25.yml` and `expected-failures-2026-07-28.yml`.
The CLI fails the run on a failure the baseline does not list, and on a listed
entry that now passes. An entry is a whole scenario, or one check written as
`scenario:check-id`. List a check, not its scenario, when the scenario's other
checks pass, so they stay enforced. The CLI counts an unmet SHOULD (a
`WARNING`) as a failure.

Most entries need the suite's own "everything server" fixture: tools such as
`test_simple_text`, `test://` resources, and the prompts, completions,
logging and subscriptions that Chickadee does not offer. Those entries are
permanent. The entries marked `DEFECT` are real protocol gaps. Fixing one makes
its entry fail as stale; delete the entry in the same pull request.

## Changing the baselines

- **A change to the MCP transport fails the suite.** Read the failing checks in
  the test's output. Fix the server, or, if the new behavior is right, change
  the baseline and say why in its comment.
- **A Dependabot bump of the package fails the suite.** A new release adds
  scenarios and checks. List a new failure only after you have read it, and
  mark a real gap as `DEFECT`.
- **A new specification revision.** Add the revision to the test's arguments
  and a baseline for it. The size of its first failure list is the estimate
  that `docs/mcp-swift-sdk.md` asks for.

To see every check of a scenario, run the CLI with `--verbose` against a live
endpoint, or add `--scenario <name>` to the test's arguments while you work.
