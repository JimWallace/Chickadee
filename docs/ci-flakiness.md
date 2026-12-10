# CI flakiness — known families

**Open: Families 2, 3, 4, 7, 8, 11 and 12.** These can still make a check red, and
the cause is not fixed in this repository. **Mitigated: Family 5.** It is closed
for monitoring since 2026-09-28, but nobody found its cause. **Fixed: Families
1, 6, 9 and 10.**

Read this file before you diagnose a red check on a PR that did not touch the
failing area. Each family keeps its original number, because code comments
and workflows cite "Family 5" and "Family 7". The investigation history, with
the evidence for each statement here, is in
[archive/ci-flakiness-history.md](archive/ci-flakiness-history.md).

A Claude Code session that diagnoses a red check reads this introduction
and the heading of each `## Family` section first. Keep one `## Family N`
heading for each family.

## The families

| # | Family | Status | Tells (how to recognize it in a log) | What to do |
|---|---|---|---|---|
| 1 | `WorkerTests.stdoutIsCaptured()` stall (#1139) | fixed | Shape (a): the test fails after about 60 s with empty stdout. Shape (b): `worker-tests` hangs to its 20-minute kill and reads `cancelled`. | The cause is gone. A new stall with this shape is a different bug. Read Family 6 first. |
| 2 | webkit grading hang, `grading-probe (webkit)` `hangs=N/12` | open (contained by a tolerance) | `hangs=1/12` on webkit; a `::warning` "AMBIENT FLAKE TOLERATED" on a PR run. The breadcrumb trail stops before `suite_done`. | A tolerated warning is not your diff. Read the breadcrumbs before you decide. |
| 3 | webkit editor smoke, post-idle execute, `smoke (webkit)` | open (contained by a retry) | `post-idle execute passed? 0 (want 1)`; a `::warning` "FLAKE RETRY". | Not your diff when one retry passes. One retry is automatic, and a second failure fails the gate. Then check the tells before you re-run. |
| 4 | `worker-tests` SIGABRT from the wedge watchdog (URLSession cancel deadlock, upstream) | open (mitigated first-party) | `worker-tests` fails (not `cancelled`) after about 5 minutes with `exited with unexpected signal code 6`. The dump has `WedgeWatchdog.abortWedgedProcess` and a `CancelState.cancel` / `withStatusRecordLock` pair. | Not your diff. One `/rerun-failed`. For a mutation shard, re-run that shard. |
| 5 | `api-tests` killed at its ceiling during a throughput collapse | mitigated (closed for monitoring) | `api-tests` reads `cancelled` at its 25-minute ceiling. Tests still complete at the tail of the log. `api-tests` passed on `main` at the same base, or on a re-run. | Not your diff if the tells match. One `/rerun-failed`. Read the `[ci-pressure]` lines. |
| 6 | `worker-tests` cancelled at its ceiling after the move to resolute | fixed | `worker-tests` reads `cancelled`. `[ci-pressure]` shows `scopes=0.0/min` with `self cpu=0.0%`. Some `WorkerDaemonTests` record "Time limit was exceeded". | It should not recur. If it does, read the printed wedge dump. |
| 7 | `build` exits 139 as Swift Build starts planning (libdispatch, upstream) | open (upstream bug; in-job retry) | Step `Build all targets and tests` red within about 90 s. Exit 139. The last build line is `[Planning 1 / N]`. `DispatchWorker` crashed in `_dispatch_event_loop_drain`. A `::warning` "Family 7 retry" on a green job is one absorbed hit. | Not your diff: nothing compiled. One `/rerun-failed`. Never read the diff for it. |
| 8 | A test lane misses the shared `.build` cache that `build` saved (cache eviction, inferred) | open (fails fast since the guard) | A `::error` "Family 8" in the `Swift test setup` step of a test lane, after "Cache not found for input keys". Before the guard: `[N / M]` compile lines inside a `Run …Tests` step, a timeout with no `Test run with` line, and "No wedge dump was written." Other lanes on the same run passed. | Not your diff. Do not use `/rerun-failed`: the cache is gone, so it misses again. Re-run all jobs, so `build` saves again. |
| 9 | Workbench shell e2e: the editor click after the toolbar insert latched onto a hidden cell, `smoke (chromium)` | fixed | Step `Run workbench shell e2e (chromium)`: `SHELL FAIL — locator.click: Timeout 30000ms exceeded`, waiting for `.jp-Cell.jp-mod-active .cm-content`, which resolves to a `data-language="markdown"` editor that "is not visible". Since the fix the probe fails at "timed out: the inserted code cell is active" instead. | It should not recur. A new hit means that the insert did not land: read the `smoke-diagnostics-chromium` trace. |
| 10 | `api-tests` statement timeout from stale planner statistics in a recycled pooled schema | fixed | A `PSQLError` in a test that seeds many rows (first seen: `CourseWideResultQueryBindLimitTests.theLearnTabSummaryReadsACoursePastTheBindLimit`). The Postgres log in the job shows `canceling statement due to statement timeout` on a query that takes under 1 s locally. | It should not recur. If it does, check that the schema came from `MigratedPostgresSchemaPool` and still has autovacuum off. |
| 11 | chromium editor kernel never reaches idle after it fetched its packages, `smoke (chromium)` | open (cause unknown; no retry) | A chromium e2e step of `smoke` fails at its kernel wait: `MARGIN FAIL — timed out: ck:kernel idle` (120 s) or `SERVER-DRIVE FAIL — kernel never reported idle` (90 s). The server log shows `xpython.wasm`, `unpack-*.wasm` and every `kernel_packages/*.tar.gz` fetched, then only `client-diagnostics` POSTs and `api/contents` polls. The notebook renders. `smoke (webkit)` passes on the same run. | Not your diff. One `rerun-failed-jobs` (it passed both times). Download `smoke-diagnostics-chromium` and record the hit in the Family 11 table. |
| 12 | `api-tests`: the worker job of a personalized assignment has no inputs after a stall (`PersonalizationGradingParityTests`) | open (product decision needed) | `browserSeedEndpointAndWorkerJobResolveIdentically()` fails at `job.personalizedInputs == inputs` with `job.personalizedInputs → nil`; the seed matches. The `POST /api/v1/worker/request` of the test logs `job_assigned`, then the log has a gap of more than 5 s. No warning names the evaluation. | Not your diff. One `/rerun-failed`. Add the hit to the Family 12 table. Do not widen the evaluation timeout in the test. |

## Before you chase a red check

Do these steps in this order.

1. **Ask if the diff can reach the failing job.** For `api-tests`, does the
   diff touch `Sources/APIServer/` or `Tests/APITests/`?
2. **Find the shape of the failure.** A job that reads `cancelled` at its
   ceiling is Family 5 or Family 6. A job that fails after about 5 minutes
   with signal 6 is Family 4. A `build` step that exits 139 is Family 7 only
   if the full signature matches.
3. **For a `cancelled` job, examine the tail of the log.**
   - Were tests still *completing* at the tail? A wedge stops. A collapse
     (Family 5) continues to finish tests slowly.
   - Did `api-tests` pass on `main` at the same base, or on a re-run of
     this commit? (Until SQLite support was removed, a second lane ran the
     same target on the same commit.)
   - What do the `[ci-pressure]` lines say? `scopes=0.0/min` with
     `self cpu=0.0%` is a stop (Family 6). A HINT line names its own cause.
   - On `main`, make sure that the `Run APITests` step ran to the budget.
     With `cancel-in-progress: false`, GitHub cancels older pending runs. A
     run that GitHub cancelled before any job started is bookkeeping, not a
     ceiling kill.
4. **Do not use per-test or per-suite durations from a Swift Testing log.**
   Swift Testing starts the clock of a test when it *schedules* the test, not
   when the test gets a parallelization slot. A healthy `api-tests` run has a
   median test duration of about 80 s. Every suite ends at about the total
   time of the run. A "slow test" in that log is an artifact.
5. **For a `build` job that exits 139**, look for all three parts of the
   signature: red within about 90 s, `[Planning 1 / N]` as the last build
   line, and `DispatchWorker` in `_dispatch_event_loop_drain`. That is Family
   7, an upstream SwiftPM crash. Answer it with one `/rerun-failed`. A crash
   in `swift-frontend` after `Compiling` lines is a compiler crash. That one
   is the PR's to find.
   A test lane that fails in `Swift test setup` with a `::error` that names
   Family 8 missed the build cache. That one needs "Re-run all jobs", not
   `/rerun-failed`.
6. **Re-run with `/rerun-failed`** on the PR, or with `rerun-failed-jobs` on
   the run. **Never push an empty commit.** An empty commit runs every flaky
   job again and makes the shared build cache key not valid.
7. **If no family matches, the failure is real or it is a new family.** To
   add a family, add a row and a `## Family N` section here.

## Family 1 — `WorkerTests.stdoutIsCaptured()` stall (issue #1139) — ROOT-CAUSED & FIXED

The cause was a fork-safety bug in the Linux script launcher of the worker.
The child process called functions that are not async-signal-safe between
`fork()` and exec, and deadlocked under load. Two shapes followed:

- **(a)** The child deadlocked after `setsid()`. The test failed at about
  60.3 s with empty stdout.
- **(b)** The child deadlocked before `setsid()`. The group kill missed, an
  unbounded `waitpid` held a thread, and the job hung to its 20-minute kill
  as `cancelled`. `rerun-failed.yml` includes `cancelled` runs for this shape.

The hand-written launcher is gone. Every worker subprocess now goes through
`executeScriptLaunch` (`Sources/Worker/ScriptExecution.swift`), built on
swift-subprocess. The replacement must still obey these rules:

- Isolate the session before any other step can fail.
- Kill the whole process group, not only one pid.
- Never do an unbounded wait on a cooperative-pool thread.
- Replace the parent environment. Do not add to it.

Subprocess-spawning `WorkerTests` suites carry `.timeLimit(.minutes(3))`. A
stall then fails as a named test, not as a silent 20-minute job kill.

## Family 2 — webkit grading hang (`grading-probe (webkit)`, `hangs=N/12`) — CONTAINED, root cause open

**Tells.** The `grading-probe` job of `browser-probes.yml` boots the server
and the notebook page 12 times for each engine. It counts iterations that did
not render a result. Webkit sometimes reports `hangs=1/12`.

**Gate policy.** Chromium: hard zero on every run. Webkit: `hangs<=1/12` is
tolerated on `pull_request` runs, with a loud `::warning`. Dispatch and
scheduled runs keep the hard zero. The probe runs weekly (Monday 04:17 UTC).

**`hangs=N/12` is not always a hang.** The counter includes a server-side 500
after a healthy grade. Read the breadcrumb trail first:

- If the trail stops **before** `suite_done`, it is this family.
- If the trail reaches `suite_done` and then `submit_failed` with a 500, it is
  a server-side failure of the result POST. That is not this family. Two such
  causes are fixed: side effects after the result save run best-effort, and
  the attempt-number write-lock failure (#1919) went away with SQLite
  support. A new one is a new bug. `run-smoke.sh` prints
  the error-level lines of the whole server log before the tail. Read them.

**Chromium is rarer, not immune.** One chromium hang (2026-08-04) did not
reproduce on a re-run. Chromium keeps its hard zero, so a chromium hang is
loud. Do not treat it as noise.

**Where a new hang starts.** The Pyodide-era trail in
`docs/archive/exec-hang-investigation.md` describes code that no longer
ships. Start from the five classes that the probe reports (`deadlock`,
`bootStall`, `dialogSteal`, `lostDispatch`, `webkitWasmCrash`) and the
enriched beacons of issue #1049. A fix must turn the hard-zero dispatch and
scheduled runs green.

## Family 3 — webkit editor smoke, post-idle execute (`smoke (webkit)`) — CONTAINED, same root cause as Family 2

**Tells.** The editor-smoke selftest reports `post-idle execute passed? 0
(want 1)`. The kernel does not run the expression. `smoke` feeds
`editor-smoke-gate`, which is a required check.

**Containment.** The webkit legs of `smoke` (the selftest and the
notebook-page e2e) get exactly one retry, with a `::warning` "FLAKE RETRY". A
second failure fails the gate. Chromium legs are strict: a chromium failure
is real the first time.

**Watch the warning rate (Families 2 and 3).** `flake-telemetry.yml` counts
the tolerated `::warning` annotations and the red probe runs each week, and
posts the count. If the count trends up, the ambient rate is rising. Then
revisit the tolerance, in either direction.

## Family 4 — `worker-tests` SIGABRT via the wedge watchdog (URLSession cancel deadlock) — MITIGATED first-party; root cause still upstream

**Tells.** `worker-tests` fails (not `cancelled`) after about 5 minutes with
`exited with unexpected signal code 6`. The crashing thread is
`WedgeWatchdog.abortWedgedProcess`. That is the watchdog doing its job. Look
elsewhere in the dump for a `CancelState.cancel` / `withStatusRecordLock`
pair. That pair is this family.

**Cause.** A lock-order deadlock in swift-corelibs-foundation's `URLSession`
on Linux. It occurs when a task is cancelled while its download completes.
The prepare phase now awaits both fetches (`fetchJobArtifacts` in
`RunnerDaemon+JobPreparation.swift`), which removes the common trigger. Other
cancellation sites remain on purpose, for example
`TestSetupCache.detachWaiter`.

**Handling.** Re-run the failed job: `/rerun-failed` on the PR, or
`rerun-failed-jobs`. In the weekly mutation sweep, a shard lost to this is not
a failed sweep. Read the other shards and re-run that one.

**Decision (2026-09-15): accept the rate.** Do not change the runner to avoid
this bug. Do not replace the async `URLSession` calls with a
completion-handler wrapper: that replaces the deadlock with a `fatalError`
crash in `TaskRegistry`. Open the decision again if one of these occurs:

- The rate rises above about one shard per sweep, or it hits `worker-tests`
  on ordinary PRs.
- It reaches a runner in production.
- swift-corelibs-foundation fixes either half of the bug. Then take the new
  Foundation.

## Family 5 — `api-tests` killed at its ceiling during a throughput collapse — MITIGATED, closed for monitoring; cause unknown

**Tells.** `api-tests` reads `cancelled` at its 25-minute ceiling, and
`swift-tests-gate` fails with `jobs not successful: api-tests`. It looks like
a wedge, but it is not one. The job still finishes tests when GitHub kills
it. Use steps 1 to 4 of the checklist above. Of the three tells that the
original entry used, only "tests still complete at the tail" is evidence. The
other two (similar suite totals, large per-test durations) are artifacts of
Swift Testing and are true of every run.

**What changed.** Two changes halved the cost of the lane, and the collapse
did not occur in 88 `main` runs after them:

- The `api-tests` container mounts `/tmp` as a tmpfs
  (`--tmpfs /tmp:rw,exec,size=2g`), as both lanes did while there was a
  SQLite lane. `exec` is necessary: the suite writes
  scripts there and runs them.
- Test applications no longer run all migrations each time. They recycle
  migrated schemas from `MigratedPostgresSchemaPool`. (The SQLite lane, since
  removed, copied a migrated template file.)

The cause of the collapse is not known. It stopped after the cost went down.
The open leads are fsync latency variance, something inside the test process,
CPU steal from a co-tenant, and a subprocess storm (21 of 376
`Tests/APITests/` files spawn a process and name a real interpreter).

**The instrument.** `StarvationRecorder` (`Tests/TestSupport/`) writes one
`[ci-pressure]` line to stderr every 30 seconds. Each line has the last window
and the totals since arming, because a ceiling kill runs no exit handler. It
arms from the `WedgeWatchdog` seam. `CHICKADEE_WORKERTESTS_STALL_SECONDS=0`
stops the watchdog abort but does not stop the recording.

| field | non-zero means |
|---|---|
| `steal` | the hypervisor gave the CPU to another tenant. Nothing here can fix it. |
| `throttled` | the kernel stopped the container for its CPU quota. |
| `io_full` | every task on the machine was blocked on disk. |
| `mem_full` | the same, for memory reclaim. |
| `kids` much larger than the CPU count | a subprocess storm. |
| `busy` high, `self cpu` low | something else in this VM uses the machine. |

`scopes/min` is the count of finished test bodies. It is the throughput.

**Rules that stay.**

- `WedgeWatchdog` cannot detect this family. It measures silence, and a slow
  lane is never silent.
- Raising the ceiling is not the lever. The median is the lever.
- Do not shard `api-tests` without a guard that proves the union of the
  shards is the whole target. Swift Testing has no shard primitive, and a
  suite outside every filter would never run.
- `repeat-test.yml` cannot reproduce a lane collapse. It loads the machine
  less than a full lane does. Read its `[ci-pressure]` lines all the same.
- **A guard pointed at a mechanism by name is a guard that changing the
  mechanism silently empties.** (This lesson came from attack note 5, the
  template change.)

**Reproduce `APITests` locally** with
`SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4`, as CI does. Without that
limit, the target crashes with SIGSEGV locally, with many AsyncKit
"Connection request timed out" errors. That crash looks like a regression in
your change, but it is not one.

## Family 6 — `worker-tests` cancelled at its ceiling after the move to resolute — ROOT-CAUSED & FIXED

**Tells.** `worker-tests` runs to its 20-minute `timeout-minutes` and reads
`cancelled`. Some `WorkerDaemonTests` record "Time limit was exceeded"
(always with `hungMakeStepIsKilledAtTheConfiguredTimeout` and
`workerDaemonReportsFallbackFailureWhenFinalReportFails`). The
`[ci-pressure]` lines show 0 % CPU from about one minute in. Nothing else
finishes. It is the opposite of Family 5: Family 6 stops completely.

**Two causes, both fixed.**

1. Foundation's `Process` leaked its exit-signal socket into sibling
   children, so `LocalHTTPTestServer.stop()` waited forever. The test server
   now launches through swift-subprocess, and `stop()` does not wait.
2. glibc 2.41 and later holds an abort lock during `posix_spawn`. A
   swift-subprocess child made by `clone3` could inherit that lock held and
   block before exec. Upstream 1.0.1 (swiftlang/swift-subprocess#365) avoids
   it: on glibc 2.34 or later the Linux child comes from `posix_spawn`, not a
   raw `clone3`, for every configuration Chickadee uses, and Chickadee depends
   on 1.0.2. The raw path survives only for setuid, setgid or setgroups, and
   for `createSession` together with `processGroupID`; do not add either
   without rereading [swiftlang/swift-subprocess#375](https://github.com/swiftlang/swift-subprocess/issues/375).
   `SubprocessSpawnRaceTests` pins it.

**Handling if it reappears.** The watchdog writes its thread table to
`/tmp/chickadee-wedge-dump-<pid>.txt`. The `worker-tests` lane prints that
file in the step "Print the wedge watchdog dump", on failure or cancel. The
test step has its own 15-minute limit, so there is time for that print. Read
the dump first. A pool thread in `futex` or `pipe_read`, with a `syscall=`
that names a `read` or a `wait`, is this shape.

Do not add a Foundation `Process` again. `scripts/no-foundation-process.sh`
fails `format-lint` on one. Use `SupervisedProcess` for a long-lived child.
Use the one-shot Subprocess helpers in
`Tests/TestSupport/InterpreterSpawn.swift` in tests.

## Family 7 — `build` exits 139 as Swift Build starts planning (libdispatch epoll use-after-free, upstream) — UPSTREAM BUG, RE-RUN ONCE

**Tells.** The `build` job fails in its `Build all targets and tests` step
about 85 s after the step starts. The log shows `Segmentation fault (core
dumped)` and `Process completed with exit code 139`. Nothing is compiled. The
last build line is `[Planning 1 / N]`, and the next line is `*** Signal 11:
Backtracing from ...`. The backtrace shows thread `DispatchWorker` crashed in
`_dispatch_event_loop_drain` in `libdispatch.so`. The four test lanes are
skipped and `swift-tests-gate` reads `failure`.

**Cause.** SwiftPM 6.4 made Swift Build the default build engine. During
planning, its tool discovery triggers a use-after-free in libdispatch's epoll
backend. It is SwiftPM that crashes, not the compiler and not a test. Upstream
reports, all open:
[swiftlang/swift-build#1786](https://github.com/swiftlang/swift-build/issues/1786),
[swiftlang/swift-corelibs-libdispatch#949](https://github.com/swiftlang/swift-corelibs-libdispatch/issues/949),
[swiftlang/swift#87033](https://github.com/swiftlang/swift/issues/87033).
The release image and the coverage run use `--build-system native`, so they
do not see it.

**In-job retry (#1698).** `scripts/ci-build-retry.sh` runs
`swift build --build-tests`. It runs it once more only when the first attempt
exited 139 with `_dispatch_event_loop_drain` in its output. Any other failure
fails on the first attempt. A hit prints a `::warning` "Family 7 retry" and
the job stays green. Two hits in one attempt fail the job.
`scripts/ci-build-retry.sh --self-test` runs in `format-lint`.

**Handling when the job is red.**

1. Comment `/rerun-failed` on the PR, or call `rerun-failed-jobs` on the run.
   Nothing in the diff was compiled, so the diff cannot be the cause. Do not
   push an empty commit.
2. If the next attempt dies with the same signature, re-run again. A repeat
   is not a reason to read the diff.
3. Any other crash in that step is not this family. That includes a segfault
   in a different thread or frame.

**Remove the retry** when the pinned toolchain carries an upstream fix. The
"try the build without each workaround" step of the semi-annual upgrade
(`docs/swift-toolchain-upgrades.md`) is the place to do it.

**Not a stall and not a test.** The job is red in under two minutes, with a
backtrace. No test binary exists yet. The `[ci-pressure]` lines and the wedge
watchdog never run.

## Family 8 — a test lane misses the `.build` cache that `build` just saved (cache eviction, inferred) — OPEN, FAILS FAST

**Tells.** One Swift test lane of `swift-tests.yml` fails, and the other
lanes on the same run pass. In the `Swift test setup` step, the restore of the
shared `.build` cache prints "Cache not found for input keys", although the
`build` job of the same run printed "Cache saved with key:" for that exact
key. The guard in `swift-test-setup` then prints a `::error` that names
Family 8 and fails the step within seconds.

Before the guard, the lane compiled cold instead. The test step showed compile
progress lines (`[N / M] ...`), hit its `timeout-minutes` before any
`Test run with` line, and the `worker-tests` wedge-dump step printed "No wedge
dump was written." That reads like a wedge, but nothing was tested.

**First seen (2026-11-03).** PRs #2787 and #2788 both changed
`Package.resolved` and ran CI at the same time. The `build` job saved the
exact-match cache (about 1.37 GB, key `Linux-build-v4-<toolchain>-<tree>`) at
02:30:00. 19 minutes later, `worker-tests` restored that key and missed.
`CACHE_HIT` was empty, so `scripts/ci-swift-test-lane.sh` built cold inside
`Run WorkerTests`. The step reached its 15-minute limit at about
`[2870 / 2914] APITests-product`. `api-tests` and `api-tests-postgres` on the
same run restored the cache and passed, so the miss is per job and depends on
timing.

**Cause (inferred, not confirmed by GitHub).** GitHub evicts Actions caches
when a repository goes over its cache size limit. Each tree saves a new
1.37 GB `.build` cache, so two PRs with new trees in flight at once can push
the cache of one of them out before all of its lanes restore it. A rarer
cause gives the same tells: two runs build the same tree at once, the save of
one warns "Unable to reserve cache" (the build job stays green), and a lane
restores before the other run finishes the upload. Before the guard, that lane
built cold and could pass. The guard makes it red, and the handling is the
same.

**The guard.** The three test lanes of `swift-tests.yml` set `build-cache: require`
on `swift-test-setup`. That mode restores like `restore`, and then fails the
step with the `::error` when the restore was not an exact hit. Each lane
`needs: build`, so a miss there is never a cold tree: the cache existed and is
gone. A cold build in a lane only spent the step budget and hid the cause.
`repeat-test.yml` and `build-probe-server` keep `restore`, because they can
run on a tree that `build` has not saved, and a cold build is their honest
cost.

**Handling.**

1. The failure is not the diff. Do not read the diff for it.
2. Do not use `/rerun-failed` or `rerun-failed-jobs`. Those re-run only the
   lane, and the lane restores the same key that is gone, so it misses again.
3. Re-run all jobs of the workflow run ("Re-run all jobs"), or push a commit
   that you need anyway. The `build` job then saves the cache again. An empty
   commit is still wrong (checklist step 6).
4. If the misses become frequent, measure the cache use of the repository
   (`gh cache list`, or `gh api repos/JimWallace/Chickadee/actions/cache/usage`)
   before you change anything. The levers are fewer saved trees or a smaller
   `.build`. Do not add `restore-keys`; the `swift-test-setup` action explains
   why.

**Cache budget (measured 2026-11-03).** The repository held 10.54 GB of cache
in 41 entries, over the 10 GB limit. A PR that changed Swift saved about
2.8 GB: the `-build-` cache (1.27 GB), the probes' `-probebuild-` cache
(0.84 GB) and, on a Docker-relevant PR, the `-release-` cache (0.66 GB) and
BuildKit layers. A cache saved on a PR ref is readable only by that PR, so
those saves serve only that PR. `docker-build.yml` now restores the release
cache and the BuildKit cache on a PR without saving them. The cost is that a
re-run of a Docker-relevant PR rebuilds the release binaries cold. The `-build-` save
stays, because the PR's own test lanes read it. The `-probebuild-` save stays
for now: without it, every probe build that loses the race with `build` is
cold, and so is every probe re-run.

## Family 9 — workbench shell e2e: the editor click after the toolbar insert latched onto a hidden cell (`smoke (chromium)`) — ROOT-CAUSED & FIXED

**Tells.** `smoke (chromium)` in `browser-probes.yml` failed at the step
"Run workbench shell e2e (chromium)", in step 4 of
`Tools/editor-smoke-test/workbench-shell-check.mjs` ("A saved setting keeps
the kernel"). The save succeeded. Then the probe clicked the toolbar button
`notebook:insert-cell-below notebook:change-cell-to-code` and clicked the
active cell's editor. The click found a markdown editor that was not
visible, and timed out after 30 s:

```
SHELL FAIL — locator.click: Timeout 30000ms exceeded.
  - waiting for locator('#jl-frame').contentFrame().locator('.jp-Cell.jp-mod-active .cm-content')
    - locator resolved to <div ... contenteditable="true" data-language="markdown" ...>
      - element is not visible
```

**Cause.** A race in the probe, not in the product. The toolbar click
returns when the DOM click is sent. `notebook-toolbar.js` then sends the two
commands through the iframe command bridge, and the insert lands about
20–40 ms later on a local machine (more on a loaded runner). The editor click
started at once. When its locator resolved before the insert landed, it found
the old active cell: the rendered markdown heading `## Task 2: Total`
(`run-cell-and-select-next` had selected it), whose editor is hidden.
Playwright re-resolves a locator only when its element leaves the DOM. A
hidden element stays attached, so Playwright retried the same element for
30 s and never saw the new code cell, which was active by then.

**Evidence (2026-11-16).** An ad hoc instrumented copy of the probe (not kept in the repository) showed the
notebook state 2 ms after the toolbar click returned: 4 cells, the active
cell the rendered heading. 250 ms later: 5 cells, the active cell the new
code cell. The bridge round trip of the insert took 20–25 ms. A copy that adds
100 ms before each bridge command reproduced the CI log exactly, on the
first run. The fixed probe passed with 100 ms and with 1000 ms added.

**Fix.** The probe counts the cells before the toolbar click, then waits
(the usual 30 s step limit) until there is one more cell and the active cell
is a code cell. Only then does it click the editor. This is a stronger check
than before: it now says when the insert does not take effect.

**Seen.**

| Date | Run | Ref |
|---|---|---|
| 2026-10-19 | 39184416569, 39341547738 | PR branches |
| 2026-10-22 | 39784232421 | `main`, scheduled |
| 2026-11-04 | 41860413720 | `main`, scheduled |
| 2026-11-10 | 42882492301, attempt 1 | PR branch; attempt 3 passed, so the tally did not count it |
| 2026-11-11 | 42976666655 | Dependabot PR #2990 |
| 2026-11-13 | 43346727113 | Dependabot PR |

**The 2026-11-16 tally.** Issue #1178 reported 8 red `smoke` runs for the
week. Only 2 of them were this family. The full job logs give:

| Count | Signature | Runs |
|---|---|---|
| 3 | Cancelled by the concurrency group ("Canceling since a higher priority waiting request ... exists"), not a failure | 42707971965, 42857670044, 42906403109 |
| 2 | Family 9 | 42976666655, 43346727113 |
| 1 | `GUIDE FAIL — the rows do not name the tasks`, both engines: the PR's own change | 42876740324 |
| 1 | `playwright install-deps` could not resolve `archive.ubuntu.com` (runner DNS) | 43049512385 (`main`, scheduled) |
| 1 | `AUTHORING-DRAFT FAIL — the kernel did not reach idle within 120000ms`, webkit, after its retry | 43102715975 |

`flake-telemetry.yml` now leaves out a leg that the concurrency group
cancelled, and counts every attempt of a run (`filter=all`), so a re-run
that passes no longer hides the red attempt before it.

**Handling.** It should not recur. If the same signature comes back, the
insert did not take effect within 30 s: the probe now fails at "timed out:
the inserted code cell is active". Download the `smoke-diagnostics-chromium`
artifact and read the order of the toolbar commands in the trace.

## Family 10 — `api-tests` statement timeout from stale planner statistics in a recycled schema — ROOT-CAUSED & FIXED

**Tells.** One `api-tests` test fails with a `PSQLError`. The Postgres log
printed at the end of the job shows `ERROR: canceling statement due to
statement timeout` (the test database sets 60 s), and the next `STATEMENT:`
line is a join that takes well under a second locally. The first case was the
`DISTINCT ON` query of
`BrightSpacePagePresenter+LatestResultSync.swift`, from
`CourseWideResultQueryBindLimitTests.theLearnTabSummaryReadsACoursePastTheBindLimit`,
which seeds 65,536 submissions and 65,536 results.

**Seen.**

| Date | Run | Ref |
|---|---|---|
| 2026-11-14 | 43563616637 | `main` |
| 2026-11-14 | 43569094796 | PR #3034 |
| 2026-11-14 | 43575574733 | `main` |
| 2026-11-16 | 43883006848 (job 133367667477) | PR #3040 |

**Cause.** The test schemas come from `MigratedPostgresSchemaPool`, which
empties a returned schema with a DELETE sweep. A DELETE leaves the table's
pages in place. When autovacuum then ANALYZEs an emptied table, `pg_class`
records `relpages > 0, reltuples = 0`. The planner scales `reltuples /
relpages` by the table's current size, so a density of zero estimates one row
however many rows the next borrower inserts. Without column statistics from an
earlier analyze of real data, which a pooled table almost never has, the planner
then joins `submissions` and `results` with a nested loop. It applies
`r.submission_id = s.id` as a join filter, not as an index condition: 65,536 ×
65,536 comparisons. The earlier test on that schema need only have left
one page behind.
Whether autovacuum (naptime 1 min) reaches the table between the sweep and the
query is a matter of timing. That is why the failure was intermittent and did
not line up with a change.

Reproduced on Postgres 16 with the two tables and their indexes, 65,536 rows
each: seed, DELETE, ANALYZE, seed again, then the query. It is cancelled at
60 s in every run. The same sequence with TRUNCATE in place of the DELETE, or
with no ANALYZE, runs in about 0.2 s. #3042 ruled out "no statistics" and
"after ANALYZE". Both of those plan well. The bad state is the one between
them: statistics taken while the table was empty, then read after it was
filled.

**Fix.** A pooled schema turns autovacuum off on its tables when it is built,
so a table that the sweep has emptied is never ANALYZEd. A table that is never
analyzed has `reltuples = -1`. The planner then estimates from the table's
real size. The return sweep TRUNCATEs every table instead of deleting from
it when any table's heap has passed 1 MiB
(`MigratedPostgresSchemaPool.truncateThresholdBytes`). That frees the dead
rows that no vacuum now removes, and it resets the table to "never analyzed".
`PostgresSchemaPoolTests` pins both halves.

**If it recurs.** A schema that does not come from the pool
(`SchemaMutatingSuites`) is migrated fresh and was never swept, so it cannot
reach this state. A test that runs `ANALYZE` or `VACUUM` itself on a pooled
schema can. To see the plan, run `EXPLAIN` on the statement from the log
against a schema in the same state. `auto_explain` cannot log a cancelled
statement.

## Family 11 — chromium editor kernel never reaches idle after it fetched its packages (`smoke (chromium)`) — OPEN, cause unknown

**Tells.** One chromium e2e step of `smoke` in `browser-probes.yml` waits for
the xeus-python kernel to report idle, and the wait expires. The message
depends on the probe:

```
MARGIN FAIL — timed out: ck:kernel idle
SERVER-DRIVE FAIL — kernel never reported idle
```

The earlier steps of the same job booted the same kernel without a problem.
The server log tail (printed by `run-smoke.sh`) shows the package fetches.
In the 2026-12-08 hit, the step's `server.log` in the
`smoke-diagnostics-chromium` artifact shows that the editor fetched `bin/xpython.wasm`, `libxeus.so`, `empack_env_meta.json`,
`unpack-*.wasm` and every `kernel_packages/*.tar.gz` with no error. After
that, the log has only `POST /api/v1/client-diagnostics` (202) and
`GET /jupyterlite/api/contents` polls until the probe gives up. The 2026-12-08
failure screenshot shows the notebook and the margin cards drawn: JupyterLab and the
Chickadee extension are up, and only the kernel is not. `smoke (webkit)`
passes on the same run.

**Seen.**

| Date | Run | Ref | Step |
|---|---|---|---|
| 2026-12-04 | 47374744496, attempt 1 (job 145190744294) | `main`, scheduled | server drive e2e; attempt 2 passed |
| 2026-12-08 | 48145173261, attempt 1 (job 147760599974) | `main`, scheduled | workbench margin e2e; attempt 2 passed |

**What is known.** It is not a regression in one change: the 2026-12-04 hit
did not repeat on a re-run, and the four scheduled runs between the two hits
were green. It is not Family 9 (no click on a hidden editor) and not the
`GRADED FAIL` caption race of 2026-12-02 (run 46813166866), which #3344 fixed.
The shape matches the `bootStall` class of Family 2 (the kernel loads and
never reaches idle), but on chromium, where Family 2 says a hang is rarer.
Chromium legs of `smoke` have no retry, so one hit makes the gate red.

**What is not known.** Why the kernel stops between the package unpack and
idle. The two hits above have no browser console and no `kernel_phase`
events, and the server does not log the body of the `client-diagnostics`
beacons. Since 2026-12-09 each probe prints a "kernel-boot diagnostics"
block on a kernel-wait timeout
(`Tools/editor-smoke-test/kernel-boot-diagnostics.mjs`): the kernel-diag
events that the editor posted (`window.__ckKernelDiag`) and the console of
the page, its frames and the kernel worker. The next step is to read that
block at the next hit: the last `kernel_phase` and any `kernel_error` show
where the boot stopped, and the worker console shows why.

**Handling.** Not your diff. Re-run the failed jobs once. Add the hit to the
table. Do not add a chromium retry or a longer kernel wait to make it green:
both hide the hang that this family is.

## Family 12 — `api-tests`: the worker job of a personalized assignment has no inputs after a stall (`PersonalizationGradingParityTests`) — OPEN, product decision needed

**Tells.** In `api-tests`, one test fails:

```
✘ Test browserSeedEndpointAndWorkerJobResolveIdentically() recorded an issue at PersonalizationGradingParityTests.swift:112:21: Expectation failed: job.personalizedInputs == inputs
↳   job.personalizedInputs → nil
↳   inputs → ["k": "6064"]
```

The seed assertion before it passes. In the server log, the
`POST /api/v1/worker/request` of the test logs `runner_polled`,
`assignment_requirements_loaded` and `job_assigned`. Then the log of the
whole process stops for more than 5 s. No line names the evaluation.

**Seen.**

| Date | Run | Ref | Notes |
|---|---|---|---|
| 2026-12-10 | 48483174801, attempt 1 (job 148943675338) | PR #3407 (`steward/mutation-deeper-2026-12-09`), tests-only | attempt 2 passed |

**Cause.** The worker claim evaluates the `=` expressions of the manifest in
a `python3` subprocess (`PersonalizationEvaluator.evaluate`). The subprocess
has a wall-clock limit of 5 s for Python, R, Lua and Octave
(`defaultTimeoutSeconds`). In the 2026-12-10 hit, the browser seed request
evaluated the same expression with no problem. One line later, at 06:17:35,
the worker request logged `job_assigned` and started its evaluation. The next
server line came at 06:17:48. GitHub received every line between 06:17:35 and
06:17:48 in one block. Thus the process (or the host) stopped for about 13 s.
The `[ci-pressure]` sampler shows the same stop: its 30 s sample after
06:17:29 came 40 s later, and the next one reads `scopes=0.0/min` with
`cpu_some=76%`. The 5 s limit probably expired during the stop, and the evaluator
threw `timedOut`. The spawn gate (`spawnGate`) is not the cause: an
evaluation can wait in its queue, but the timeout starts only after the
wait.

The evaluator throws, but nothing reports it.
`PersonalizationSubstitution.resolve` catches every error and records it in
`Resolution.evaluationError`. `gradingInputs` reads only the evaluated values
and returns nil. `WorkerJobRoutes` then sends the job with
`personalizedInputs: nil` and writes no log line. The log cannot show which
error it was, because no code logs it. The timing makes `timedOut` the
probable error.

**Effect in production.** This is not only a test problem. When a loaded
server stops for 5 s during a claim, the runner gets a job with no
`_ck_inputs` file. Each generated script that reads a per-student value then
fails closed (the doc comment of `gradingInputs` states this). The student gets a fail that the submission did not cause, and
no log line shows why. The browser seed endpoint has the same fallback.

**Decision for the maintainer.** The test is correct: it finds a real
fallback. Do not change the test. The product needs one of these:

1. Make the claim fail when an evaluation error occurs. Throw
   `WorkerJobError.internalInconsistency`, as the claim does when the dataset
   deal number fails. The stale-claim sweep then retries the job. Cost: a
   broken expression (not a stall) makes every claim of that assignment fail
   until an instructor fixes it.
2. Try the evaluation again once, on `timedOut` only, before the claim sends
   the job. Cost: a claim can take two timeouts, up to about 14 s for Python.
3. Only log the `evaluationError` on both grading paths. Cost: the wrong
   grade stays; only the diagnosis becomes possible.

Each choice also needs a log line that names the error, so that the next hit
shows the cause directly.

**Handling.** Not your diff. Re-run the failed jobs once. Add the hit to the
table. Do not widen the timeout or loosen the assertion in the test.

## Structural problems → current state

The CI tools that exist because of these families:

- **Triage is by hand.** `ci-triage.yml` gave each failed log and this file
  to a small model, which posted a comment naming the family. It was removed
  in 2026-11 because it needed an API key. Read the log against the steps in
  "Before you chase a red check".

1. **A bot's only re-kick was a new SHA.** Fixed. Comment `/rerun-failed` on
   a PR (`rerun-failed.yml`, OWNER, MEMBER and COLLABORATOR only). It re-runs
   only the failed and cancelled runs for the current head SHA through
   `rerun-failed-jobs`, and keeps every green result.
2. **Compounding probability.** A UI PR used to roll several flaky jobs on
   each run. The Family 1 fix and the webkit tolerances removed most of that.
3. **Silent stalls.** Fixed at three layers: bounded waits in the runner,
   `.timeLimit` on suites that can stall, and the job-level `timeout-minutes`
   as the last guard. `WedgeWatchdog` aborts with a thread table after 300 s
   of silence (`CHICKADEE_WORKERTESTS_STALL_SECONDS`; 0 stops the abort).
4. **A rare failure had no reproduction tool.** Fixed. `repeat-test.yml`
   (Actions tab, "Repeat a test") runs one `--filter` selection up to N times
   on the CI image and stops at the first failure. It reproduces the flake of
   one test, not the load of a full lane.

## History

The full investigation of each family, the measurements, the rejected options
and the evidence index are in
[archive/ci-flakiness-history.md](archive/ci-flakiness-history.md).
