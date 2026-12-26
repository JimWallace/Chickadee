# Chickadee documentation index

This file lists every document in `docs/`. Each document holds its own rules
and evidence. The rules for the whole repository are in the root `CLAUDE.md`.
The rules for one area are in the `CLAUDE.md` of that area (the root
`CLAUDE.md`, "Where the Area Rules Live").

When you add a document to `docs/`, add one line for it here. The `docs-audit`
agent reports a document that has no line, and a line for a document that does
not exist.

## Architecture and grading

- [architecture.md](architecture.md) — system architecture: targets, grading pipeline, auth, sandboxing, MCP, deployment
- [rest-api.md](rest-api.md) — the HTTP interfaces for programs: the runner protocol, the `/api/v1` endpoints, the JupyterLite contents API, and the LTI, GitHub, OAuth and MCP endpoints
- [grading-integrity.md](grading-integrity.md) — what a submission can do to its own grade today, the decisions, and the four-phase plan (#2223)
- [assignment-types.md](assignment-types.md) — a declared Assignment / Lab / Class activity type: what it controls, the rules each type carries, how a new item gets its type, and the rows that break a rule (phases 1 to 3 shipped)
- [failure-detail.md](failure-detail.md) — how much of a failing test a student sees: `full`, `actualOnly` and `verdictOnly`
- [manifest-format-v2.md](manifest-format-v2.md) — implemented: the manifest (`TestProperties`) review, the v2 envelope and its phased rollout
- [runner-capability-profiles.md](runner-capability-profiles.md) — runner capability matching, the language gate, `minimumRunnerVersion`
- [feature-interactions.md](feature-interactions.md) — the shared objects that several features read or write, and the rule for each; the `interaction-review` agent's map
- [fitness-functions.md](fitness-functions.md) — the inventory of automated checks that hold the architecture
- [database-design.md](database-design.md) — the rules for a new table, migration and query; the schema guards, the statement budgets and the `db-review` agent

## Browser grading and the wasm runner

- [runner-wasm-serving.md](runner-wasm-serving.md) — how the Embedded-Swift wasm runner is optimized, cached and kept small
- [runner-wasm-swift-6-4-review.md](runner-wasm-swift-6-4-review.md) — what the Swift 6.4 move changed for the browser wasm, measured
- [swift-wasm-review-checklist.md](swift-wasm-review-checklist.md) — the review checklist for a Swift PR that targets WebAssembly

## Languages

- [language-declaration.md](language-declaration.md) — language is declared, never inferred, and the per-site `?? .python` table
- [authoring-parity.md](authoring-parity.md) — what a non-Python author can and cannot do, and which gaps are correct refusals
- [adding-a-xeus-kernel.md](adding-a-xeus-kernel.md) — the runbook for a new language: both halves, the compiler-invisible list, the parity checklist
- [r-support.md](r-support.md) — first-class R: runtime, personalization, renderers
- [cpp-support.md](cpp-support.md) — first-class C++: upload-only, the `.sh` wrapper, single-TU inclusion, the literal refusals
- [cpp-assignment-language-decision.md](cpp-assignment-language-decision.md) — the C++ memo, superseded in part; it still governs why C++ has no browser kernel
- [java-support.md](java-support.md) — first-class Java: why upload-only, the `.sh` wrapper, the three measured traps
- [multi-language-audit.md](multi-language-audit.md) — the Lua-to-Racket audit, with a "Status at merge" section
- [program-io.md](program-io.md) — the `programIO` pattern kind: stdin in, stdout graded, per language

## The notebook editor and JupyterLite

- [jupyterlite.md](jupyterlite.md) — the vendored editor and kernels: environments, import checks, re-vendoring, patches, stdin transports
- [kernel-boot-cost.md](kernel-boot-cost.md) — what a kernel boot costs, and on-demand package loading
- [notebook-editor-extension.md](notebook-editor-extension.md) — the Chickadee JupyterLite extension: theme, hidden chrome, bridge commands, page events, build and vendor
- [notebook-editor-kernel-boot.md](notebook-editor-kernel-boot.md) — the "Kernel Unknown" boot failure, its mitigation and the shipped isolation fix
- [notebook-editor-smoke-test.md](notebook-editor-smoke-test.md) — the pre-merge browser smoke test for the editor
- [notebook-editor-help.md](notebook-editor-help.md) — student help: what each editor notice means and what to do
- [lecture-notebooks.md](lecture-notebooks.md) — shipped: ungraded lecture notebooks that open in the editor, backed by a test setup with no assignment row
- [notebook-guide.md](notebook-guide.md) — tests anchored to notebook cells by name, and the student guide the editor reads

## Authoring and personalization

- [authoring-editors.md](authoring-editors.md) — the suite editor, the notebook write-back, the language seed and server-side auto-compute
- [auto-compute.md](auto-compute.md) — auto-compute in the pattern-family editor
- [mcp-file-uploads.md](mcp-file-uploads.md) — `begin_upload`: how an agent delivers a large local file byte for byte, and why its token is a header
- [mcp-authoring-roadmap.md](mcp-authoring-roadmap.md) — the MCP authoring roadmap, largely delivered, and its tool index (`MCPRoadmapDocSyncTests` reads it)
- [assignment-versioning.md](assignment-versioning.md) — content version history: capture, read, restore
- [inputs.md](inputs.md) — global and section inputs: literals, `=` expressions, `$name` references
- [personalization-phase1.md](personalization-phase1.md) — the per-student seed contract (`CHICKADEE_ASSIGNMENT_SEED`)
- [personalization-pattern-families.md](personalization-pattern-families.md) — per-student values in pattern families
- [personalization-eval-runtime.md](personalization-eval-runtime.md) — where, and in which language, personalization expressions run
- [personalization-solution-notebooks.md](personalization-solution-notebooks.md) — per-student answers in notebooks and their reference solutions
- [personalization-drift-prevention-plan.md](personalization-drift-prevention-plan.md) — the plan that prevents drift between personalization and the solution
- [datasets.md](datasets.md) — per-student datasets (#1083)
- [datasets-course-library.md](datasets-course-library.md) — the per-course dataset library: versions and dictionary, attachments, the course cohort seed, the student Data page, the MCP tools, clone and bundle, `formatNoise`, the ranked-activity refusal and the dealt partition; opens with a Status table
- [fhir-datasets-plan.md](fhir-datasets-plan.md) — FHIR NDJSON datasets in the course library: P1–P3 built (shared, whole file); Bundle upload, sampling by patient and a live feed planned
- [dataset-kinds-plan.md](dataset-kinds-plan.md) — plan: one dataset component for many kinds of data (tables, record lists, FHIR, graphs, signals); Stage A is built, the rest is planned
- [dataset-shared-delivery.md](dataset-shared-delivery.md) — link a dataset that is the same for many students into the editor working copy instead of writing a copy per student: a whole file to the shared extraction (step 1), a partition part to a part stored once (step 2), and a sample that covers its whole file stored as no sample at save time (step 3)
- [examples/r-lab9-trial/](examples/r-lab9-trial/) — a worked R lab: starter, solution, data and test scripts for each tier
- [examples/fhir/](examples/fhir/) — the FHIR feed for HLTH 230 Assignment 3: a reproducible generator, the `chickadee_fhir.py` helper with its checks, and a proposed Question 4 with its reference solution and tests
- [examples/miniweb/](examples/miniweb/) — an HLTH 230 unit on how the web works and a search-engine lab: a generated fictional web (URL to HTML), starter and solution notebooks, six stage tests, and a check of the link farm lesson
- [examples/miniweb/activity/](examples/miniweb/activity/README.md) — a 50-minute `bestMetric` contest after the lab: students write one `score(features)` function, graded by nDCG@5 on hidden health queries whose judgments are grader-only on the worker
- [search-business-game.md](search-business-game.md) — design draft: a three-year game in which each student runs a search company from 1996 to 2000, on a crawlable web delivered as a keyed (URL to HTML) course dataset with one version per game year; crawl budget enforced by a metered fetch at grading
- [examples/miniweb/house/](examples/miniweb/house/README.md) — the game's two house engines, Lycrawl (LYCR, 1996: breadth-first crawl, word count) and Googolplex (GOOG, 1998: PageRank-ordered crawl, PageRank ranking, spam penalties), with a prototype of the three game years that checks the story

## Courses, roles and students

- [multi-course-roles.md](multi-course-roles.md) — per-course roles (#417): enrollment-row `CourseRole`, gates, staff invites
- [course-terms.md](course-terms.md) — course year and term, the two course-code resolvers, cloning for a new term
- [slip-days.md](slip-days.md) — student-managed slip days (#1228)
- [solution-visibility.md](solution-visibility.md) — the post-deadline solution reveal and its slip-day ceiling
- [unlockable-labs.md](unlockable-labs.md) — assignment prerequisites and sticky per-student unlocks
- [lti-1-3.md](lti-1-3.md) — LTI 1.3 tool support, and why a launch opens a new window
- [github-submissions.md](github-submissions.md) — submitting from GitHub and course repositories, with the "What reaches GitHub" data table
- [brightspace-setup.md](brightspace-setup.md) — BrightSpace grade-sync operator runbook

## Class activities

- [collaborative-class-assignments.md](collaborative-class-assignments.md) — shipped: contribution assignments and class goals
- [class-activities.md](class-activities.md) — shipped: leaderboards, bots, round robins, hills and brackets (#1508)
- [class-composite.md](class-composite.md) — shipped: each student renders one slot of a shared image, composed live on the projector
- [bug-hunt-code-map.md](bug-hunt-code-map.md) — shipped: a bug hunt's reference code on the projector, lit part by part as the class covers it
- [lab-groups.md](lab-groups.md) — shipped: lab groups and in-lab sessions: a session per (activity, group), a join code for the room, every class activity run once per group, each lab's meeting times from UW's Schedule of Classes

## Achievements and avatars

- [achievements-unification.md](achievements-unification.md) — one achievements model, endpoint and editor; phases A to C shipped, phase D not finished
- [achievement-rewards.md](achievement-rewards.md) — partly shipped (S1 to S5): achievements at the assignment, course and site levels, one award ledger, and a wardrobe item as a reward
- [custom-wardrobe-items.md](custom-wardrobe-items.md) — proposed: instructors compose their own rings, backdrops, faces and wearables from site templates and a checked palette, granted by their course's achievements
- [result-celebration.md](result-celebration.md) — the result-page celebration: the 100% moment, the bird, and the Earned toast
- [student-avatars.md](student-avatars.md) — generated avatars and the per-course pseudonymous handle
- [avatar-species.md](avatar-species.md) — eleven avatar species on one shared skeleton, the colourway decides the species, the trait weights, the prototype findings; opens with a Status table
- [student-wardrobe.md](student-wardrobe.md) — cosmetic choices for the avatar, kept apart from earned status

## MCP and AI

- [admin-mcp.md](admin-mcp.md) — the read-only admin diagnostics MCP surface
- [mcp-swift-sdk.md](mcp-swift-sdk.md) — why the server does not use the official Swift MCP SDK, how the SDK and the conformance suite test it instead, and when to decide again
- [ai-assisted-feedback.md](ai-assisted-feedback.md) — an instructor's own AI agent drafts feedback on written reasoning through MCP, behind two opt-in gates and staff review
- [assignment-review.md](assignment-review.md) — the `chickadee-review` Claude Code plugin: rule-based checks plus read-only reviewer agents for one assignment, and its pilot log (#2747)
- [mcp-client-allowlist-brief.md](mcp-client-allowlist-brief.md) — the implementation brief for the MCP client allowlist
- [compliance/](compliance/) — the UW approval package: student-data audits, tool and data-flow inventories

## UI

- [ui-design.md](ui-design.md) — the design system: tokens, component vocabulary, page archetypes, the guards and the usability heuristics
- [elementary-spike.md](elementary-spike.md) — the finished Leaf-to-Elementary migration: where the views live, the traps, the guards, the known remainder

## Operations, CI and releases

- [release-process.md](release-process.md) — versions at merge time, `changelog.d/` fragments, and cutting a minor release
- [release-gate.md](release-gate.md) — deploy modes set on the admin page, admin approval of held releases, and contract changes (kernels, grading) only in a minor
- [zero-downtime-deploy.md](zero-downtime-deploy.md) — blue-green deploys, the `chickadee-deployer` daemon, read-only deploy oversight
- [mac-runner.md](mac-runner.md) — a bonus runner on an Apple Silicon Mac under Docker Desktop: the arm64 runner image, sizing, the launchd updater
- [operational-diagnostics.md](operational-diagnostics.md) — observability tables, log events, metrics endpoint, ops runbook
- [live-board-cache.md](live-board-cache.md) — the live board's refresh: the fingerprint 304, the shared roster snapshot, the hot-path count and the wall's stop time
- [load-testing.md](load-testing.md) — `chickadee-loadtest`: simulated deadline traffic on the runner poll and the status poll, and one class activity in a lecture
- [database-performance.md](database-performance.md) — query counts, load and plans measured at one course's scale; the rules that came out of them; the baseline and the weekly check (`Tools/perf-bench/`)
- [performance-program.md](performance-program.md) — the weekly performance cycle, the count-based ratchets, and how to tune the production server, Postgres and runners
- [perf-log.md](perf-log.md) — the weekly performance numbers, one section a week, written by the task in `Tools/perf-bench/weekly-task.md`
- [dependency-updates.md](dependency-updates.md) — Dependabot PRs land on their own; the regenerated bytes, the `dependency-update-failed` issues, the tokens
- [ci-flakiness.md](ci-flakiness.md) — CI flake families; start here before you chase a red check on an unrelated PR
- [swift-toolchain-upgrades.md](swift-toolchain-upgrades.md) — the semi-annual Swift upgrade: where the pins live, its traps, the verification gauntlet
- [vapor-5-migration.md](vapor-5-migration.md) — what Vapor 5 changes, the Vapor 4 preparation already done, and what is left for the move
- [testing-conventions.md](testing-conventions.md) — the test rules in full, with the reason for each
- [mutation-testing-pilot.md](mutation-testing-pilot.md) — the RunnerCore mutation-testing pilot: what a run costs and finds
- [mutation-trend.md](mutation-trend.md) — how to read a series of mutation runs
- [mutation-triage.md](mutation-triage.md) — the protocol that turns mutation survivors into tests
- [dead-code-scan.md](dead-code-scan.md) — the weekly Periphery Pro scan: reading its report, results that are not dead code, updating the tool and the token
- [../Tools/maintenance/README.md](../Tools/maintenance/README.md) — the nightly steward, the one scheduled maintenance task on the maintainer's machine: its jobs, its rules and how to set it up; [nightly.md](../Tools/maintenance/nightly.md) is the order of work and the calendar

## History

- [archive/](archive/) — finished-era documents; nothing there describes current behaviour. Among them: the Pyodide-to-xeus migration (`xeus-python-grading-*`), the RunnerCore wasm migration, the language-handling review, the 2026-08 UI consistency audit, the editor freeze investigation, the 2026-10 abstraction survey, the per-language kernel postmortems and the CI flake history
- `CHANGELOG.md` (from 0.6.0), `CHANGELOG-0.5.md` (the 0.5 series) and `CHANGELOG-0.4.md` (0.1.0 to 0.4.x), at the repository root — release history
