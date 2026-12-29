import Testing
import VaporTesting

@testable import APIServer

/// JupyterLiteAppIndexMiddleware intercepts a bare JupyterLite app-directory URL
/// (`/jupyterlite/notebooks?path=…`, which Notebook 7 builds when it opens a
/// document in a stray new tab) and returns a tiny self-closing page — instead of
/// booting a SECOND editor there — so the stray tab closes itself and never boots
/// a kernel. Deeper paths and the `index.html` itself are left untouched, so the
/// in-iframe editor is unaffected.
@Suite struct JupyterLiteAppIndexMiddlewareTests {

    private func makeApp() async throws -> Application {
        let app = try await Application.make(.testing)
        app.middleware.use(JupyterLiteAppIndexMiddleware())
        // Stand in for FileMiddleware: only the real index.html resolves.
        app.get("jupyterlite", "notebooks", "index.html") { _ in "NOTEBOOKS_INDEX" }
        app.get("jupyterlite", "lab", "index.html") { _ in "LAB_INDEX" }
        return app
    }

    @Test func bareNotebooksDirReturnsSelfClosingPage() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(
                .GET, "/jupyterlite/notebooks?path=users%2Fx%2Fassignment.ipynb"
            ) { res async in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("window.close()"))
                // Must NOT boot a second editor — no redirect to index.html.
                #expect(res.headers.first(name: "Location") == nil)
            }
        }
    }

    @Test func trailingSlashAlsoSelfCloses() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/lab/") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("window.close()"))
                #expect(res.headers.first(name: "Location") == nil)
            }
        }
    }

    @Test func indexHtmlPassesThrough() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/notebooks/index.html") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string == "NOTEBOOKS_INDEX")
            }
        }
    }

    @Test func deeperPathPassesThrough() async throws {
        try await withApp(try await makeApp()) { app in
            // e.g. /jupyterlite/notebooks/api/contents/… — more than two
            // components, so it is NOT a bare app dir and must fall through.
            try await app.asyncTest(.GET, "/jupyterlite/notebooks/api/contents/x") { res async in
                #expect(res.status == .notFound)  // no route → 404, NOT a redirect
            }
        }
    }

    @Test(arguments: ["lab", "notebooks", "tree", "edit", "consoles", "repl"])
    func everyAppDirectorySelfClosesWithAnUncachedHTMLPage(_ directory: String) async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.GET, "/jupyterlite/\(directory)") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.contentType == .html)
                #expect(res.headers.first(name: .cacheControl) == "no-store")
                // The CSP hash admits exactly this script body.
                #expect(
                    res.body.string.contains("<script>\(JupyterLiteAppIndexMiddleware.selfCloseScript)</script>"))
                #expect(
                    res.body.string.contains(
                        "You can close this tab and return to your assignment."))
            }
        }
    }

    @Test func headSelfClosesAndOtherMethodsPassThrough() async throws {
        try await withApp(try await makeApp()) { app in
            try await app.asyncTest(.HEAD, "/jupyterlite/notebooks") { res async in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == "no-store")
            }
            try await app.asyncTest(.POST, "/jupyterlite/notebooks") { res async in
                #expect(res.status == .notFound)
            }
        }
    }

    @Test func thePathIsMatchedAfterPercentDecoding() async throws {
        try await withApp(try await makeApp()) { app in
            // An encoded letter still names the notebooks app.
            try await app.asyncTest(.GET, "/jupyterlite/%6Eotebooks") { res async in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("window.close()"))
            }
            // An encoded slash decodes to `//jupyterlite/lab`, which does not
            // start with `/jupyterlite/`.
            try await app.asyncTest(.GET, "/%2Fjupyterlite%2Flab") { res async in
                #expect(res.status == .notFound)
            }
        }
    }

    @Test func nonAppDirPassesThrough() async throws {
        try await withApp(try await makeApp()) { app in
            // /jupyterlite/build/… is a vendored asset tree, not an app dir.
            try await app.asyncTest(.GET, "/jupyterlite/build/100.abc.js") { res async in
                #expect(res.status == .notFound)
            }
        }
    }
}
