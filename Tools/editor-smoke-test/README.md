# Notebook editor smoke test

A headless-browser smoke test that boots the **real** JupyterLite notebook
editor against a running `chickadee-server` and asserts the Pyodide kernel
actually comes up and runs a cell.

This is the gate the recent editor breakages slipped through. `swift test`, the
render tests, and `BrowserRunnerJSTests` all prove code/templates *resolve* —
none of them put a browser in front of the editor, so a change that loads the
page but **blocks the kernel worker** (the COEP cross-origin-isolation attempt)
or leaves a **dead kernel** ("Kernel Unknown") passes CI and only fails in front
of a student. This test catches that class of regression before it ships.

See `docs/notebook-editor-smoke-test.md` for the rationale, phasing, and the
open greenlight decisions (browser matrix, blocking-vs-advisory, CI wiring).

## Two checks

- **`editor-check.mjs`** (default; run via `selftest.sh`) — drives
  `/jupyterlite/repl` standalone: kernel boots, `input()` round-trips over
  SharedArrayBuffer, the app workers spawn under isolation, and a deliberately
  no-sync config still freezes (so the detector is real).
- **`notebook-page-check.mjs`** — the **full authenticated end-to-end** against
  the REAL student page. It seeds a browser-graded assignment over the HTTP API
  (register instructor → create course → auto-enroll → upload a browser test
  setup → register + log in a student), then opens `/testsetups/:id/notebook`
  (the isolated parent that embeds the editor iframe AND spawns our grading /
  freeze workers) and asserts: the page is cross-origin isolated, the app
  workers spawn (the #986 regression, on the *real* page), the editor loads the
  notebook from the Drive, and a real **Submit** runs in-browser grading and
  renders a passing result. Run it with:

  ```bash
  SMOKE_BROWSER=webkit SMOKE_CHECK=notebook-page-check.mjs ./run-smoke.sh
  ```

  CI runs both checks under the Chromium + WebKit matrix.

## On a kernel-wait timeout

Each check that waits for the kernel to reach idle uses
`kernel-boot-diagnostics.mjs`. When that wait expires, the check prints a
block between `--- kernel-boot diagnostics` and `--- end kernel-boot
diagnostics ---`, then fails as before. The block holds the kernel-diag
events that the editor posted to its parent page (`window.__ckKernelDiag`:
`kernel_phase`, `kernel_error`, and the size of `shell_assets`), and the
last 400 console lines of the page, its frames and the kernel worker, each
with the URL of its source. A passing run prints nothing more. See
`docs/ci-flakiness.md`, Family 11.

## What it asserts

Loading `/jupyterlite/repl/index.html` (the same Pyodide kernel + vendored
assets the student editor embeds, served through the same middleware chain —
including the cross-origin-isolation headers):

1. the editor shell mounts and the kernel boots;
2. a trivial cell **executes** (`7*191` → `1337`) — real liveness, not an
   internal flag;
3. **no blocked-resource errors** (`ERR_BLOCKED_BY_RESPONSE`, COEP/CORP
   refusals) appear in the console or network — this is exactly what the COEP
   attempt tripped, when the cross-origin-isolated page refused its own
   fast-path-served kernel worker;
4. **`input()` round-trips without hanging** — a cell calls `input()` and the
   harness answers the stdin prompt; the echo must come back. This needs the
   service worker (or SAB) for synchronous stdin, so it catches the "Page
   Unresponsive" freeze (#959) the trivial cell sails right through.

It is deliberately **auth-free**: the REPL and the vendored Pyodide/JupyterLite
assets are public static content, so no course/student seeding is needed — yet a
header/middleware regression still surfaces because the assets flow through the
real chain.

## Running it

```bash
# one-time: install the browser
cd Tools/editor-smoke-test
npm ci
npx playwright install chromium

# build the server (once), then run against a single config
swift build                      # from the repo root
./run-smoke.sh                   # boots a server, runs the check, tears down
```

Each boot gets a throwaway Postgres database, which
`scripts/lib/scratch-database.sh` creates with `psql` and drops on exit. It
connects as the test suite does: `localhost:5432`, user and password
`postgres`, overridden by `TEST_DATABASE_HOST`, `TEST_DATABASE_PORT`,
`TEST_DATABASE_USER` and `TEST_DATABASE_PASSWORD` (see "Local development" in
the root README).

`run-smoke.sh` honours `CHICKADEE_SERVER_BIN` and `PORT`; the `SMOKE_*` knobs
(`SMOKE_SIMULATE_FROZEN`, `SMOKE_SIMULATE_NO_SYNC`, `SMOKE_EXPECT_ISOLATED`,
`SMOKE_BROWSER`) are read by `editor-check.mjs`. The editor is cross-origin
isolated unconditionally, so there is no server-side isolation flag.

`SMOKE_SCREENSHOT_DIR` collects failure diagnostics. `run-smoke.sh` gives each
check and engine its own subdirectory (`<check>-<engine>/`), and copies the
whole server log there when the check fails. The workbench, toolbar, guide and
graded checks save a screenshot after each step and one on a failure. The
workbench shell check also saves, on a failure, a full-page screenshot, a
screenshot of `#jl-frame`, the browser console and a Playwright trace
(`trace.zip`, opened with `npx playwright show-trace`). The CI `smoke` job sets
the variable and uploads the directory as the `smoke-diagnostics-<engine>`
artifact when a step fails.

`SMOKE_BROWSER` selects the engine: `chromium` (default), `webkit` (the Safari
engine — install with `npx playwright install webkit`), or `firefox`. CI runs the
selftest under **both Chromium and WebKit**; run WebKit locally before shipping
editor changes, since every Safari-class editor bug we have shipped was invisible
to a Chromium-only check:

```bash
SMOKE_BROWSER=webkit ./selftest.sh
```

To point the check at an already-running server instead, call the check directly:

```bash
node editor-check.mjs http://127.0.0.1:8080
```

## Self-test (proving the guard discriminates)

`selftest.sh` runs the check three ways against the same build: the editor must
**boot isolated, survive losing the service worker (SharedArrayBuffer), and the
freeze probe must still catch a no-sync editor** — so the smoke test can't
silently rot into something that passes no matter what:

```bash
./selftest.sh
```

Demonstrated result:

```
=== selftest 1/3: default boot — expect PASS (isolated, SharedArrayBuffer path) ===
crossOriginIsolated = true
SMOKE PASS — kernel ran 7*191=1337 and input() round-tripped (isolated=true)

=== selftest 2/3: service worker disabled — expect PASS (SAB independent of the SW) ===
crossOriginIsolated = true
SMOKE PASS — kernel ran 7*191=1337 and input() round-tripped (isolated=true)

=== selftest 3/3: no SW and no SAB — expect FAIL (input freeze) ===
crossOriginIsolated = false
SMOKE FAIL — input() did not return — editor froze on stdin (no service worker / SAB)
```

The freeze case (3) rewrites `jupyter-lite.json` in-flight (`SMOKE_SIMULATE_FROZEN=1`)
to disable the service-worker manager — the #959 config — so the `input()`
probe is *proven* to catch the freeze, not just asserted to.

## Notes

- `node_modules/` and the downloaded browser are **not** committed (see
  `.gitignore`); `package-lock.json` pins Playwright.
- The benign `@jupyterlab/codemirror-extension:commands … No provider for
  INotebookTracker` console error is the bare REPL (no notebook tracker) and is
  ignored — it is not a blocked-resource signal and does not fail the check.
