// Tests/APITests/Guards/ContentSecurityPolicyInlineScriptTests.swift
//
// Guards the #1516 fix: `'unsafe-inline'` is out of the CSP `script-src`, and
// the vendored JupyterLite entry points keep booting because their inline
// bootstraps are allowed by hash on their own responses only.
//
// The AppScan run of 2026-09-11 reported this as a High (CVSS 8.2) on three
// URLs, but the header is global — every response carried it.  What makes it
// worth a test rather than a one-line fix is that neither direction of a
// regression is loud: putting `'unsafe-inline'` back restores the finding
// silently, and a stale editor hash breaks the editor page BEFORE any kernel
// is fetched, which is upstream of everything the editor smoke test measures.

import ChickadeeTestSupport
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import APIServer

@Suite struct ContentSecurityPolicyInlineScriptTests {

    /// The entry point of the vendored editor that the notebook page frames.
    private static let vendoredEditorEntryPoint =
        repositoryRoot
        .appendingPathComponent("Public", isDirectory: true)
        .appendingPathComponent(EditorInlineScriptHashes.vendoredEditorDirectory)
        .appendingPathComponent("lab/index.html")

    /// Skips, visibly, in a checkout without the vendored editor. The tree is
    /// committed, so CI always has it, and there a skip fails the job.
    static let requiresVendoredEditor: ConditionTrait = .enabled(
        if: FileManager.default.fileExists(atPath: vendoredEditorEntryPoint.path),
        "requires the vendored editor under Public/")

    /// The `script-src` directive out of a rendered policy string.
    private func scriptSrc(in csp: String) -> String? {
        csp.split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("script-src ") }
    }

    private func makeApp(editorInlineScriptHashes: [String] = []) async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(
            SecurityHeadersMiddleware(editorInlineScriptHashes: editorInlineScriptHashes))
        app.get("headers") { _ in Response(status: .ok, body: .init(string: "ok")) }
        app.get("jupyterlite", "lab", "index.html") { _ in
            Response(status: .ok, body: .init(string: "<html></html>"))
        }
        return app
    }

    // MARK: - The policy itself

    @Test func cSPScriptSrcForbidsInlineExecution() async throws {
        // The reported finding, asserted on a real response rather than on the
        // constant, so a future per-request rewrite cannot reintroduce it
        // behind the constant's back.
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/headers") { res in
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                let directive = try #require(
                    scriptSrc(in: csp), "CSP carries no script-src directive; got: \(csp)")
                #expect(
                    !directive.contains("'unsafe-inline'"),
                    """
                    script-src must not permit inline execution (AppScan High, \
                    CVSS 8.2, #1516). Put page JS in a Public/*.js file and \
                    replace event-handler attributes with delegated listeners; \
                    got: \(directive)
                    """
                )
            }
        }
    }

    @Test func cSPStillPermitsEvalForTheEditor() async throws {
        // Not cosmetic: JupyterLab compiles JSON-schema validators at run time,
        // and narrowing this to 'wasm-unsafe-eval' was measured to leave the
        // editor unable to activate its plugins.  The scan does not flag it.
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/headers") { res in
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                #expect(scriptSrc(in: csp)?.contains("'unsafe-eval'") == true)
            }
        }
    }

    @Test func editorInlineScriptHashesRideOnlyTheEditorsOwnResponses() async throws {
        // The hashes are the editor's allowance, not the application's. A page
        // a student logs into must offer no inline allowance of any kind — not
        // even one narrowed to a script it does not serve.
        let hash = "'sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='"
        try await withApp(try await makeApp(editorInlineScriptHashes: [hash])) { app in
            try await app.asyncTest(.GET, "/jupyterlite/lab/index.html") { res in
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                #expect(
                    scriptSrc(in: csp)?.contains(hash) == true,
                    "editor responses must carry the vendored inline-script hashes; got: \(csp)")
            }
            try await app.asyncTest(.GET, "/headers") { res in
                let csp = res.headers.first(name: "Content-Security-Policy") ?? ""
                #expect(
                    scriptSrc(in: csp)?.contains(hash) == false,
                    "application responses must carry no inline-script hash; got: \(csp)")
            }
        }
    }

    @Test func strayEditorTabPageIsAdmittedByThePolicyItIsServedUnder() async throws {
        // The one inline script Chickadee itself still serves. It stays inline
        // because the page's only job is to close the tab the instant it
        // paints — an external script adds a round trip before that and a
        // failure mode where the tab stays open. So the hash and the page must
        // be built from the same constant, and this proves they are: hash the
        // script as it appears in the served body, and require the served
        // policy to admit exactly that.
        let hashes = [JupyterLiteAppIndexMiddleware.selfCloseScriptSourceExpression]
        let app = try await Application.make(.testing)
        app.middleware.use(SecurityHeadersMiddleware(editorInlineScriptHashes: hashes))
        app.middleware.use(JupyterLiteAppIndexMiddleware())
        try await withApp(app) { app in
            try await app.asyncTest(.GET, "/jupyterlite/notebooks") { res in
                #expect(res.status == .ok)
                let inline =
                    EditorInlineScriptHashes
                    .executableInlineScriptBodies(inHTML: Data(res.body.string.utf8))
                #expect(inline.count == 1, "the stray-tab page should carry one inline script")
                let served = res.headers.first(name: "Content-Security-Policy") ?? ""
                let directive = try #require(scriptSrc(in: served))
                for body in inline {
                    let expression = EditorInlineScriptHashes.sourceExpression(forScriptBody: body)
                    #expect(
                        directive.contains(expression),
                        """
                        the page's inline script is not admitted by its own \
                        script-src — it would be blocked, and the tab would \
                        never close. Got: \(directive)
                        """
                    )
                }
            }
        }
    }

    @Test func scriptSrcRendersHashesAfterTheKeywords() {
        let directive = SecurityHeadersMiddleware.scriptSrc(inlineScriptHashes: ["'sha256-a='"])
        #expect(directive == "script-src 'self' 'unsafe-eval' blob: 'sha256-a='")
        #expect(
            SecurityHeadersMiddleware.scriptSrc(inlineScriptHashes: [])
                == "script-src 'self' 'unsafe-eval' blob:")
    }

    // MARK: - The hash derivation

    @Test func executableInlineScriptExtractionSkipsDataBlocksAndExternalScripts() throws {
        let html = """
            <html><head>
            <script src="/app.js?v=1"></script>
            <script id="seed" type="application/json">{"a":1}</script>
            <script type="module">import('./x.js');</script>
            <script>var a = 1;</script>
            </head></html>
            """
        let bodies =
            EditorInlineScriptHashes
            .executableInlineScriptBodies(inHTML: Data(html.utf8))
            .map { String(bytes: $0, encoding: .utf8) }
        #expect(bodies == ["import('./x.js');", "var a = 1;"])
    }

    @Test func typeAttributeIsReadLikeTheBrowserReadsIt() {
        // The HTML spec matches the attribute name and its value without
        // regard to case, accepts either quote, and strips the value's
        // surrounding whitespace before it compares it.  The two data blocks
        // are the ones that a narrower reading would let in.  The scanner
        // does not read an unquoted value: it counts that tag as executable,
        // which is right for `module` and only adds a hash for a data block.
        let html = """
            <script TYPE="APPLICATION/JSON">upper-data</script>
            <script type='application/json'>single-quoted-data</script>
            <script type=" text/javascript ">padded</script>
            <script type="application/javascript">legacy</script>
            <script type="">empty</script>
            <script type=module>unquoted</script>
            <script Type="Module">mixed-case</script>
            """
        let bodies =
            EditorInlineScriptHashes
            .executableInlineScriptBodies(inHTML: Data(html.utf8))
            .map { String(bytes: $0, encoding: .utf8) }
        #expect(bodies == ["padded", "legacy", "empty", "unquoted", "mixed-case"])
    }

    @Test func aScriptBodyThatNamesAScriptTagStartsNoNewElement() {
        // Inside a script element the browser looks only for the end tag.
        // An open tag in the body text is text, so the scan resumes after
        // the end tag, not inside the body.
        let html = """
            <script>var tag = "<script";</script>
            <script>var b = 2;</script>
            """
        let bodies =
            EditorInlineScriptHashes
            .executableInlineScriptBodies(inHTML: Data(html.utf8))
            .map { String(bytes: $0, encoding: .utf8) }
        #expect(bodies == [#"var tag = "<script";"#, "var b = 2;"])
    }

    @Test func hashIsTakenOverTheScriptBodyExactly() {
        // The CSP hash is over the element's text content verbatim — no
        // trimming, no re-encoding.  `echo -n 'var a = 1;' | openssl dgst
        // -sha256 -binary | openssl base64` is the reference.
        #expect(
            EditorInlineScriptHashes.sourceExpression(forScriptBody: "var a = 1;")
                == "'sha256-+dZ6udsWxNVoGfScAq7t5IIF5UJb4F6RhjbN6oe1p4w='")
    }

    @Test func deriveReportsNothingRatherThanAnEmptyAllowList() throws {
        // A silently-empty derivation reads exactly like a correct one, which
        // is the #1330 lesson.  An absent tree and a tree with no inline
        // script must both answer nil, so the caller cannot report an empty
        // allow-list as a working one.
        #expect(EditorInlineScriptHashes.derive(publicDirectory: "/nonexistent-public") == nil)

        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("ck-csp-\(UUID().uuidString)", isDirectory: true)
        let editor = empty.appendingPathComponent(
            EditorInlineScriptHashes.vendoredEditorDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: editor, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        try Data("<html><script src=\"/a.js\"></script></html>".utf8)
            .write(to: editor.appendingPathComponent("index.html"))
        #expect(EditorInlineScriptHashes.derive(publicDirectory: empty.path) == nil)
    }

    @Test func deriveWalksEveryVisibleHTMLFileAndReturnsSortedHashes() throws {
        // Entry points in subfolders, one with an upper-case extension, a
        // repeated bootstrap, and three things that the walk must pass over:
        // a hidden folder, a non-HTML file, and an entry that cannot be read.
        let publicDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ck-csp-\(UUID().uuidString)", isDirectory: true)
        let editor = publicDirectory.appendingPathComponent(
            EditorInlineScriptHashes.vendoredEditorDirectory, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: publicDirectory) }

        func write(_ html: String, to relativePath: String) throws {
            let url = editor.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(html.utf8).write(to: url)
        }
        let served = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot"]
        for (index, body) in served.enumerated() {
            try write("<html><script>\(body)</script></html>", to: "app\(index)/index.html")
        }
        try write("<html><script>golf</script></html>", to: "notebooks/INDEX.HTML")
        try write("<html><script>alpha</script></html>", to: "repl/index.html")
        try write("<html><script>hidden</script></html>", to: ".cache/index.html")
        try write("<script>not-a-page</script>", to: "lab/bootstrap.js")
        // A folder whose name ends in `.html`: the walk lists it, and reading
        // it as a file fails, for root too.
        try FileManager.default.createDirectory(
            at: editor.appendingPathComponent("broken.html", isDirectory: true),
            withIntermediateDirectories: true)

        let hashes = try #require(
            EditorInlineScriptHashes.derive(publicDirectory: publicDirectory.path),
            "one unreadable entry must not drop the whole allowance")
        let expected = (served + ["golf"])
            .map { EditorInlineScriptHashes.sourceExpression(forScriptBody: $0) }
            .sorted()
        #expect(hashes == expected)
    }

    @Test(Self.requiresVendoredEditor) func vendoredEditorTreeYieldsItsInlineScriptHashes() throws {
        // Completeness, against the bytes FileMiddleware actually serves. The
        // vendored tree has an inline bootstrap per app entry point; a
        // derivation that found none would leave the editor with no allowance
        // at all, and nothing else in the suite would notice.
        let publicDirectory = repositoryRoot.appendingPathComponent("Public", isDirectory: true)
        let entryPoint = Self.vendoredEditorEntryPoint

        let hashes = try #require(
            EditorInlineScriptHashes.derive(publicDirectory: publicDirectory.path),
            "the vendored editor tree must yield inline-script hashes")
        #expect(
            hashes.count >= 6,
            "expected one bootstrap per editor entry point, found \(hashes.count)")
        #expect(hashes.allSatisfy { $0.hasPrefix("'sha256-") && $0.hasSuffix("'") })
        #expect(Set(hashes).count == hashes.count, "hashes must be de-duplicated")

        // The hash for the entry point the notebook page actually frames must
        // be in the set — a derivation that walked the wrong subtree, or read
        // a stale copy, would still produce a plausible-looking list.
        let inline =
            EditorInlineScriptHashes
            .executableInlineScriptBodies(inHTML: try Data(contentsOf: entryPoint))
        #expect(inline.count == 1, "lab/index.html should carry exactly one inline bootstrap")
        for body in inline {
            #expect(hashes.contains(EditorInlineScriptHashes.sourceExpression(forScriptBody: body)))
        }
    }
}
