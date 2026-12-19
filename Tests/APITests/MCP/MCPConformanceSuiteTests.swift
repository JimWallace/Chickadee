// Tests/APITests/MCP/MCPConformanceSuiteTests.swift
//
// Runs the official MCP conformance suite (Tools/mcp-conformance, pinned) as a
// client against the live /mcp endpoint, once at each protocol era the server
// speaks. Each era has an expected-failures baseline beside the package. The
// suite exits non-zero on a failure the baseline does not list, and also on a
// listed failure that now passes, so the baseline cannot go stale.
//
// Most of what a baseline lists is the suite's "everything server" fixture: a
// scenario that calls a tool named `test_simple_text` or reads a prompt
// fails here because Chickadee has no such tool or prompt, and never will.
// The scenarios that test the protocol itself (discover, the handshake,
// tools/list, the HTTP header rules, DNS rebinding) are the ones that matter;
// Tools/mcp-conformance/README.md says which is which and how to update a
// baseline.
//
// The api-tests lane and the nightly coverage run install the package with
// `npm ci` before they run this target. Where the package is not installed,
// the trait skips the suite. The trait is local rather than in
// HostConditionTraits.swift because it checks a package of this repository,
// not a tool on the host, and only this suite uses it.

import ChickadeeTestSupport
import Foundation
import Testing

@Suite(
    .serialized, .timeLimit(.minutes(10)),
    .enabled("requires npm ci in Tools/mcp-conformance") {
        FileManager.default.isExecutableFile(atPath: conformanceCLI.path)
    })
struct MCPConformanceSuiteTests {
    @Test(arguments: ["2025-11-25", "2026-07-28"])
    func conformsAtRevision(revision: String) async throws {
        try await withLiveMCPServer(injectingToken: true) { server in
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent("mcp-conformance-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: output) }
            let baseline = conformanceDirectory.appendingPathComponent("expected-failures-\(revision).yml")

            let run = try await runTool([
                conformanceCLI.path, "server",
                "--url", server.endpoint.absoluteString,
                "--spec-version", revision,
                "--expected-failures", baseline.path,
                "--output-dir", output.path,
            ])
            #expect(
                run.succeeded,
                """
                The conformance suite at \(revision) found a failure that \
                expected-failures-\(revision).yml does not list, or a listed one \
                that now passes (exit \(run.exitCode)).
                \(run.stdout)
                \(run.stderr)
                """)
        }
    }
}

private let conformanceDirectory = repositoryRoot.appendingPathComponent("Tools/mcp-conformance")
private let conformanceCLI = conformanceDirectory.appendingPathComponent("node_modules/.bin/conformance")
