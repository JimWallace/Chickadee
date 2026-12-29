// APIServer/Views/NotebookBody.swift
//
// The notebook editor's body: the toolbar, the dismissible notices, the
// failure panel, the loading panel, the JupyterLite iframe and the page
// scripts. `NotebookPage` renders it as the whole page, and `WorkbenchPage`
// renders it in its right-hand pane. It takes plain values and no request.
//
// Every id, data attribute, iframe attribute and script tag here is read by
// `Public/notebook*.js`, `Public/browser-runner.js` and the isolation
// middleware. Change none of them without changing their readers.

import Core
import Elementary
import Foundation

struct NotebookBody: HTML {
    let testSetupID: String
    let notebookURL: String
    let jupyterLiteEditorURL: String
    let downloadURL: String?
    /// "browser" | "worker".
    let gradingMode: String
    let browserUnsupported: Bool
    let showSubmit: Bool
    let isClosed: Bool
    let isReadOnly: Bool
    let canSaveToAssignment: Bool
    /// "assignment" | "solution".
    let fileKind: String
    let isTemplateView: Bool
    let viewToggleURL: String?
    let solutionViewURL: String?
    let isStudentSolutionView: Bool
    let workingCopyMtime: Int
    /// Rendered into a workbench pane, not as the whole page.
    let embedded: Bool
    let aiFeedbackNotice: Bool
    /// The cache-busting version on the script URLs.
    let appVersion: String
    /// The declared language when it has an editor kernel, for the loading
    /// panel and the kernel chip. Nil names "the kernel" instead.
    var kernelLanguage: String?
    /// The viewer's bird for the loading panel, or nil for no bird.
    var bootBird: AvatarPresentation?
    /// The assignment title and its due date for the toolbar, shown only
    /// when this body is the page.
    var assignmentTitle: String?
    var dueLabel: String?
    var dueISO: String?
    var dueNote: String?
    /// A lecture notebook: no Submit, no upload, and a reset to the
    /// instructor's version (`NotebookContext.isLecture`).
    var isLecture = false
    /// The CSRF token for the ⋯ menu's "Reset to starter" form. Nil leaves
    /// the item out.
    var csrfToken: String?
    /// The patterns the editor extension reads defined names with
    /// (`LanguageDescriptor.definitionLinePatterns`), passed to it by
    /// notebook-toolbar.js.
    var definitionPatterns: [String] = []
    /// The previewed student's guide (NB6b). It gives the editor the task
    /// headers, with no outline beside the editor.
    var previewGuideURL: String?
    /// Whether the editor may use the server-backed drive (#469,
    /// `NotebookContext.serverDrive`).
    var serverDrive = false
    /// A staff draft's unpublished edits, kept beside it when the stored
    /// notebook changed elsewhere (#2925): the file's name and its download URL.
    var draftBackup: (name: String, url: String)?
    /// The kernel's boot files as JSON (`KernelAssetList`), read by
    /// `kernel-asset-telemetry.js` to measure how much of the boot came over
    /// the network. Empty renders no measurement.
    var kernelAssetsJSON = ""

    var body: some HTML {
        // The `.main` override only when this body is the page.
        if !embedded {
            PageStyle(
                """
                /* Override the 900px max-width for this page only.  The default .main also
                   carries a 2rem top+bottom margin (styles.css) — wasted vertical space on the
                   editor page, where every pixel counts on laptops/iPads — so trim it to a
                   hairline top margin and no bottom margin.

                   Emitted only when this body *is* the page.  Embedded (#1266: inlined into
                   the workbench, in the same document as the edit half) `.main` belongs to the
                   host, which sizes itself to the viewport — restyling it from here would
                   reach outside this half and fight `.main-fullbleed`. */
                .main { max-width: 100%; padding: 0 1rem; margin: .5rem auto 0; }
                """
            )
            // The page's one h1. The editor fills the page, so it is not shown.
            // Embedded, the workbench's edit half has the h1.
            h1(.class("visually-hidden")) { "Notebook editor" }
        }
        PageStyle(
            """
            /* Closed-assignment "view only" notice. */
            .nb-closed-notice { color: var(--gray-600); font-size: var(--text-base); }

            /* The JupyterLite editor needs room and a pointer; it is unusable on a phone.
               Below 640px we hide the editor surface and show a notice instead.  Tablets
               (641px+) keep the full editor. */
            .nb-smallscreen-notice { display: none; }
            @media (max-width: 640px) {
                .notebook-header,
                #jl-frame,
                #js-nb-fallback,
                #nb-device-warning, #nb-slow-notice,
                #nb-browser-support-warning,
                #nb-results,
                #browser-runner-status { display: none; }
                /* The panel itself is the global .standin-panel; only its appearance at
                   this breakpoint is page-specific. */
                .nb-smallscreen-notice { display: block; }
            }
            """
        )
        div(.class("notebook-header")) {
            NotebookToolbar(
                notebook: self,
                status: span(
                    .class("nb-status"), .id("nb-status"), .role("status"),
                    .custom(name: "aria-live", value: "polite"), .custom(name: "aria-atomic", value: "true"),
                    .tabindex(-1)
                ) {})
            // NB5: shown under Submit when an attempt is graded.
            if showsGuide {
                NotebookGradedToast(bird: bootBird)
            }
        }
        // The three dismissible notices below are revealed by
        // notebook-preflight.js. They do not block: the editor still loads
        // beneath them.
        FlashBanner(.warning) {
            div(.class("toolbar")) {
                span {
                    strong { "Browser not fully supported." }
                    " You can keep working; your submission is still graded on our servers."
                }
                " "
                dismissButton(id: "nb-browser-support-dismiss", label: "Dismiss browser notice")
            }
        }
        .attributes(.id("nb-browser-support-warning"), .hidden)
        FlashBanner(.warning) {
            div(.class("toolbar")) {
                span {
                    strong { "Low memory." }
                    " If the notebook slows or the kernel stops, use a laptop or desktop."
                }
                " "
                dismissButton(id: "nb-device-warning-dismiss", label: "Dismiss memory notice")
            }
        }
        .attributes(.id("nb-device-warning"), .hidden)
        // The slow-boot notice. notebook-preflight.js writes its title and text
        // from FALLBACK_COPY.slow (notebook-preflight-core.js) when it reveals
        // it. The file input is a second upload path, because the editor may
        // never start.
        FlashBanner(.warning) {
            div(.class("toolbar")) {
                span {
                    strong(.class("js-nb-slow-title")) {}
                    " "
                    span(.class("js-nb-slow-text")) {}
                }
                " "
                // A lecture notebook takes no submission, so it has no upload.
                if !isLecture {
                    uploadInput(id: "nb-slow-upload-file")
                    " "
                }
                helpLink(
                    "https://github.com/JimWallace/Chickadee/blob/main/docs/notebook-editor-help.md#the-editor-is-slow-to-load",
                    "More help ")
                " "
                dismissButton(id: "nb-slow-notice-dismiss", label: "Dismiss loading notice")
            }
        }
        .attributes(.id("nb-slow-notice"), .hidden)
        // A staff draft whose stored notebook changed elsewhere (#2925). The
        // editor opened the stored version; the earlier edits are in a file
        // beside it, which this links to.
        if let draftBackup {
            FlashBanner(.warning) {
                div(.class("toolbar")) {
                    span {
                        strong { "Saved version opened." }
                        " Your earlier edits are in "
                        a(.href(draftBackup.url), .custom(name: "download", value: draftBackup.name)) {
                            draftBackup.name
                        }
                        "."
                    }
                }
            }
            .attributes(.id("nb-draft-backup-notice"))
        }
        div(.class("nb-smallscreen-notice standin-panel"), .role("note")) {
            h2(.class("standin-panel-title")) { "Open on a larger screen" }
            p(.class("standin-panel-text")) {
                "The notebook editor needs a tablet or computer. Please reopen this "
                    + "assignment on a larger screen to edit and submit your notebook."
            }
        }
        fallbackPanel
        // The loading panel sits over the iframe while the editor starts. The
        // iframe loads underneath it, and nothing about the mount changes.
        // A student's editor has the task outline beside it (NB4, frame 18a);
        // notebook-guide.js fills it from the guide.
        if showsGuide {
            div(.class("nb-workspace")) {
                nav(.id("nb-outline"), .class("nb-outline"), .ariaLabel("Tasks"), .hidden) {}
                stage
            }
        } else {
            stage
        }
        div(.id("nb-results"), .class("nb-results"), .hidden) {}
        div(
            .id("browser-runner-status"), .class("nb-status"), .role("status"),
            .custom(name: "aria-live", value: "polite"), .custom(name: "aria-atomic", value: "true"), .hidden
        ) {}
        for path in Self.scripts {
            script(.src(asset(path))) {}
        }
        script(
            .src(asset("/browser-runner.js")), .data("setup-id", value: testSetupID),
            .data("grading-mode", value: gradingMode)
        ) {}
    }

    /// The student guide and its outline: a student's own notebook, never the
    /// workbench, a template or a solution.
    private var showsGuide: Bool { showSubmit && !embedded }

    /// The guide the editor draws: the student's own, or a previewed
    /// student's, or none.
    private var guideURL: String {
        if let previewGuideURL { return previewGuideURL }
        return showsGuide ? "/testsetups/\(testSetupID)/notebook-guide.json" : ""
    }

    private var stage: some HTML {
        div(.class("nb-stage")) {
            NotebookBootPanel(kernelLanguage: kernelLanguage, bird: bootBird)
            editorFrame
        }
    }

    /// The editor iframe. notebook.js boots it after the capability preflight
    /// resolves (mountEditor sets the iframe src from data-editor-url), not
    /// eagerly here: an eager boot raced the preflight's service-worker
    /// registration and IndexedDB probes and intermittently left the kernel
    /// dead. On phones notebook.js skips the mount, so the iframe stays
    /// about:blank.
    private var editorFrame: some HTML {
        iframe(
            .id("jl-frame"),
            .class(embedded ? "jl-frame jl-frame-embedded" : "jl-frame"),
            .title("Notebook editor"),
            .data("setup-id", value: testSetupID),
            .data("grading-mode", value: gradingMode),
            .data("browser-unsupported", value: String(browserUnsupported)),
            .data("notebook-url", value: notebookURL),
            .data("editor-url", value: jupyterLiteEditorURL),
            .data("working-copy-mtime", value: String(workingCopyMtime)),
            .data("server-drive", value: String(serverDrive)),
            .data("read-only", value: String(isReadOnly)),
            .data("definition-patterns", value: definitionPatternsJSON),
            .data("guide-url", value: guideURL),
            .data("kernel-assets", value: kernelAssetsJSON),
            .src("about:blank"),
            .custom(name: "loading", value: "eager")
        ) {}
    }

    /// The page scripts, in load order. `browser-runner.js` follows them with
    /// its own data attributes.
    private static let scripts = [
        "/notebook-boot.js",
        "/notebook-preflight-core.js",
        "/notebook-preflight.js",
        "/grading-shared.js",
        "/r-grading-shared.js",
        "/lua-grading-shared.js",
        "/octave-grading-shared.js",
        "/runner-support-sources.js",
        "/grading-executors.js",
        "/kernel-asset-telemetry.js",
        "/notebook-core.js",
        "/notebook.js",
        "/notebook-toolbar.js",
        "/notebook-guide.js",
        "/notebook-graded.js",
    ]

    /// `definitionPatterns` as a JSON array for the data attribute.
    private var definitionPatternsJSON: String {
        guard let data = try? JSONEncoder().encode(definitionPatterns) else { return "[]" }
        return String(bytes: data, encoding: .utf8) ?? "[]"
    }

    private func asset(_ path: String) -> String {
        "\(path)?v=\(appVersion)"
    }

    /// The failure panel, shown only when the editor failed: notebook-preflight.js
    /// hides the editor and reveals it. A slow boot uses the notice above
    /// instead (#2028). The js- classes are the hooks notebook-preflight.js
    /// rewrites; the standin-panel classes carry the look.
    private var fallbackPanel: some HTML {
        section(.id("js-nb-fallback"), .class("standin-panel"), .role("alert"), .hidden) {
            h2(.class("standin-panel-title js-nb-fallback-title")) { "Editor did not load" }
            if isLecture {
                p(.class("standin-panel-text js-nb-fallback-text")) {
                    "This lecture notebook could not open in the editor."
                }
            } else {
                p(.class("standin-panel-text js-nb-fallback-text")) {
                    "To submit your work, upload your "
                    code { ".ipynb" }
                    " file."
                }
                p(.class("standin-panel-text")) {
                    uploadInput(id: "nb-upload-file")
                }
            }
            p(.class("standin-panel-text")) {
                "If the problem continues, "
                a(.id("nb-reset-editor-link"), .href("/reset-editor")) { "reset the notebook editor" }
                " or read the "
                helpLink(
                    "https://github.com/JimWallace/Chickadee/blob/main/docs/notebook-editor-help.md",
                    "notebook editor help ")
                "."
            }
            details {
                summary { "Diagnostic details" }
                pre(.id("js-nb-fallback-details")) {}
            }
        }
    }

    private func uploadInput(id: String) -> some HTML {
        input(
            .type(.file), .id(id), .accept(".ipynb,application/json"), .ariaLabel("Upload your .ipynb file"))
    }

    private func dismissButton(id: String, label: String) -> some HTML {
        button(.type(.button), .id(id), .class("btn action-btn"), .ariaLabel(label)) { "Dismiss" }
    }

    /// A link to the docs on GitHub, in a new tab, with the external icon.
    /// It writes the anchor by hand and does not use `NewTabLink`, because
    /// `notebook-slow-notice.test.mjs` reads this body.
    private func helpLink(_ url: String, _ text: String) -> some HTML {
        a(.href(url), .target(.blank), .rel("noopener noreferrer")) {
            text
            Icon("i-external")
            span(.class("visually-hidden")) { "(opens in a new tab)" }
        }
    }
}

extension NotebookBody {
    /// The body for a `NotebookContext`, the values the route and the
    /// workbench build.
    init(_ context: NotebookContext, appVersion: String, csrfToken: String? = nil) {
        self.init(
            testSetupID: context.testSetupID,
            notebookURL: context.notebookURL,
            jupyterLiteEditorURL: context.jupyterLiteEditorURL,
            downloadURL: context.downloadURL,
            gradingMode: context.gradingMode,
            browserUnsupported: context.browserUnsupported,
            showSubmit: context.showSubmit,
            isClosed: context.isClosed,
            isReadOnly: context.isReadOnly,
            canSaveToAssignment: context.canSaveToAssignment,
            fileKind: context.fileKind,
            isTemplateView: context.isTemplateView,
            viewToggleURL: context.viewToggleURL,
            solutionViewURL: context.solutionViewURL,
            isStudentSolutionView: context.isStudentSolutionView,
            workingCopyMtime: context.workingCopyMtime,
            embedded: context.embedded == true,
            aiFeedbackNotice: context.aiFeedbackNotice,
            appVersion: appVersion,
            kernelLanguage: context.kernelLanguage,
            bootBird: context.bootBird,
            assignmentTitle: context.assignmentTitle,
            dueLabel: context.dueLabel,
            dueISO: context.dueISO,
            dueNote: context.dueNote,
            isLecture: context.isLecture,
            csrfToken: csrfToken,
            definitionPatterns: context.definitionPatterns,
            previewGuideURL: context.previewGuideURL,
            serverDrive: context.serverDrive,
            draftBackup: context.draftBackupFileName.flatMap { name in
                context.draftBackupURL.map { (name, $0) }
            },
            kernelAssetsJSON: context.kernelAssetsJSON
        )
    }
}
