# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows Semantic Versioning.

Earlier releases are archived: the 0.5 series (0.5.0 – 0.5.x, the first
full course offering and the move to a multi-course pilot) in
[CHANGELOG-0.5.md](CHANGELOG-0.5.md), and 0.1.0 – 0.4.669 in
[CHANGELOG-0.4.md](CHANGELOG-0.4.md).

## [Unreleased]

## [0.7.0] - 2026-12-30

### Changed

- **Chickadee 0.7.0.** The first minor of the multi-course pilot, cut before the Winter 2027 term. It ships the student-contract changes held on `main` since 0.6.93: the RunnerCore browser artifact re-vendored, the xeus kernels re-vendored against their current channel builds with their metadata written in a fixed order (#3594), jupyterlite-core 0.8.8, and the editor extension and CodeMirror dependency updates. Each student's browser downloads the editor and kernels again once, on the first visit after the deploy. jupyterlite-xeus 6 and untarjs 6 are deferred to a later minor. scipy and statsmodels stay out of the browser Python kernel; a course that needs them gets them back case by case, in a minor (#3122). Read before approving the deploy: a Java `variable_equality` pattern family now needs a `Class.field` name in `args[0]` (families stored in the old form still validate), and an unreadable setup zip is now an error where it was recorded as an empty archive.

### Added

- **Usage statistics on the admin MCP surface.** A new read-only tool, `get_usage_summary`, reports how much Chickadee was used across a set of academic terms, for annual reports such as an APR. It covers course offerings, enrolled and active students, instructors and TAs, assignments by type and language, student submissions, lab openings, AI-feedback releases, tournaments and integration use. Results come with a per-term breakdown and optional per-course rows. It covers a calendar year by default, or takes explicit terms, and `scope: "mine"` limits it to the caller's own courses. Counts only: per-course student counts below 5 are withheld.

### Fixed

- **A very small corrupt test setup zip is no longer recorded as an empty one.** A setup zip of 64 bytes or less that `unzip` cannot read (0 bytes, or cut off after a few bytes) was saved as an assignment version with no files, because the listing answered every unreadable zip with no entries and the empty-archive check only looked at the file size. The version snapshot now asks `unzip` directly: a valid empty archive still records as empty, and an unreadable one fails with a typed error. `restore_assignment_version` and `get_assignment_version` treat an unreadable live zip as differing from every version, so a restore still repairs it. Instructor uploads already refuse a corrupt zip before it is stored.

### Fixed

- **A Dependabot update is judged again when its `minor-release` label is removed.** `dependabot-auto.yml` now also runs on `unlabeled` for that label, because before a removal started no run and a build-only update such as #3358 waited without auto-merge (#3456).

### Changed

- **Chickadee's editor extension builds against JupyterLab 4.6.7 packages** (`@jupyterlab/apputils` 4.7.7, `cells`, `notebook` 4.6.7, `coreutils` 6.6.7, `services` 7.6.7, `@lumino/widgets` 2.11). These are build-time only: JupyterLite supplies them at run time, and the built extension bundle is unchanged. It replaces Dependabot #3468, which conflicted with #3591.

### Fixed

- **A kernel rebuild gives the same bytes again (#3594).** The build now writes the package list of each kernel environment and the logo map of each kernel spec in a fixed order. Before, the order changed from run to run, and the `revendor` check failed on every pull request that changed the kernel inputs. The committed kernels change once, in this order only.

### Fixed

- **The MCP server follows three 2026-07-28 transport rules that the official conformance suite checks.** A request whose `MCP-Protocol-Version` header disagrees with its `_meta` version gets HeaderMismatch (-32020), even when the body names an unknown version; it got -32022. A modern `initialize` or `ping` gets HTTP 404 and -32601, because that revision removed both, and a 2025-11-25 client still reaches them. A refused `resources/read` names the requested URI in `error.data.uri`.

### Changed

- **A Claude Code session can prepare a minor release, with the maintainer's permission.** The project settings now ask before a session edits `VERSION`, `ChickadeeVersion.swift` or `CHANGELOG.md`, or runs `scripts/assemble-release.sh`. They refused the three edits before, and let the script run without a prompt.

### Changed

- **The xeus kernels are re-vendored to their channels' current builds.**
  `.github/workflows/revendor-kernels.yml` locked the unchanged
  `Tools/jupyterlite/environment-*.yml` files again
  (`Tools/jupyterlite/locks/`), rebuilt `Public/jupyterlite/` from the new
  locks and verified it before this pull request was opened.

### Changed

- **Correct doc comment on the result source.** The comment on `APIResult.source` said the value is nil on old rows. The `results.source` column is NOT NULL since v0.1.0, so the comment now says that. No behaviour changes.

### Fixed

- **Exact coverage counts in the nightly report.** The nightly coverage run now builds with atomic coverage counters. Parallel tests lost counter increments, so the lcov report showed negative counts (2^64-1) and a 0 count on a line that a test reaches, which hid or invented coverage gaps.

### Changed

- **Tests for coverage gaps from run 49163424628.** New tests pin these refusals: another student cannot read a stored result; an arena result post lands only on a waiting match; a reveal-token spend and a dataset download need a setup with an assignment; an MCP account name already in use is refused; a section rename to a blank name keeps the old name; a malformed slip-day refund ID and an unknown group source are refused; `create-solution` refuses an upload-only assignment with no notebook; a dataset version that does not exist is 404; a content file that the item does not hold is 404. They also pin the data export: a second request while one is pending reports progress, and a request after a failure removes the old archive. No behaviour changes.

### Changed

- **Tests for coverage gaps from run 50823291968.** New tests pin these paths: the web Type select saves a type or refuses it with the rule; a version restore that breaks the declared type is refused; `get_lecture_notebook` refuses a bad id, an unknown item and a stored notebook that does not parse; the edit Save trims the LEARN assessment id and refuses an uploaded assignment notebook that is not JSON; the new-assignment Save refuses a blank name; an unknown tournament schedule and a visible board on a class composite are refused; a family that the authored order leaves out is appended; a user with no enrollment has no slip-day claim state; the Achievements page shows the recompute notice. The Python check renderers now have tests for infinities, `mustDifferFrom`, required constructs and the `Series` and `ndarray` types. No behaviour changes.

### Changed

- **Tests for coverage gaps from run 51071952557.** New tests pin these paths: the MCP authorize screen refuses a missing or unknown client and an unregistered redirect URI with a plain 400 and no redirect; a bad response type or PKCE method goes back to the client as an OAuth error with the state and issuer; a request with no scope gets the whole scope ceiling; the consent submit refuses a client that dropped its redirect URI and a stored request without an S256 challenge; the token endpoint refuses an unsupported grant, a missing verifier, an unknown code and a missing refresh token; client registration refuses metadata it cannot read and more than five redirect URIs; the worker HMAC check refuses a non-numeric timestamp without spending the nonce, and refuses every request when the secret is blank; the course-section tools refuse a malformed or unknown section id; the modern MCP transport refuses a missing or different protocol-version header and an `Mcp-Name` value that is not valid base64; `runZipProcess` refuses an executable that does not exist. No behaviour changes.

### Fixed

- **The important dates parser no longer stops the server on a date line with no colon** (for example a `DTSTART;TZID=...` line that the feed folds before its colon). The parser skips that line; it does not unfold it, so it does not read the date of that line.

### Fixed

- **A rare flake in the lab schedule refresh test.** The test read the schedule again at exactly 23 hours after the time it gave the sweep. The stored check time can decode up to about 100 ns later than that time, so the instant could read as "not yet". The test now adds the 23 hours to the stored check time, which is exact, so it still tells `<` from `<=`.

### Changed

- **Tests for APIServer mutation survivors (batch 100).** New tests check the R pattern-family renderer and the LTI grade sync queue. The R existence guard looks the name up in the submission only and fails with `failed()`, a multi-line case label stays one comment line, the variable block sits one blank line below the header, the `input:` line keeps a quoted name quoted, and four more type aliases map to their R predicates. No queue entry point writes a row for a course off AGS or for a validation run, "push all" queues only this setup's submitters and overrides, and the launch retry touches only the launching student's rows in the launch course. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 101).** New tests check the Octave pattern-family renderer and the queued BrightSpace grade removals. The Octave input line separates arguments with ", ", an empty expected-value reference falls back to the literal, the per-student preamble binds each name and fails closed, and the existence guard fails, not errors, for a missing or non-function target. A removal that failed for good is not retried, a Class activity or an empty LEARN identifier removes nothing, a grade source of another student, assignment or submission kind does not stop a removal, a removal dropped for a push is not counted, and the sync log of a removal names the student, the assignment and the LEARN grade item. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 102).** New tests check the Python plot and cell-content notebook-check renderers and the MCP course resolution. The default labels of `numericArrayClose`, `figureCount` and `cellContains` are pinned, with the 30-character cut of a long needle, and so are the tolerance keywords, the minimum figure count, the escaped variable name and the regex search of a `cellContains` check. An ambiguous course code gives the exact refusal over the resolver and over a write tool, a read tool takes the newest offering, a key is trimmed, an unknown key is named, and a read takes the newest offering when the account is enrolled in none. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 103).** New tests check the shared Python pattern-family template helpers and the worker HMAC middleware. The call context joins its arguments with ", " and says "(no input)" for a call with no arguments, a family variable is declared after a section variable of the same name, the case header escapes the family name, and an empty expected reference keeps the literal. The per-student references are only per-student names, in sorted order, and the preamble checks a one-name tuple with its trailing comma and escapes each key. The middleware defaults (a 60-second window, a 300-second nonce, a 256-byte worker id) are pinned, a future timestamp is refused and one exactly at the edge is accepted, the secret is trimmed, an upper-case body hash is accepted, the nonce row key and expiry are checked, a 409 does not mark the worker active, an empty nonce header is refused, and the worker id cap counts UTF-8 bytes. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 104).** New tests check the active-course resolution of a request and the starter run of a validation. The session keeps the active course when a course that sorts first is added, a new session starts from the first course, and each course tab carries its role, term and URL key. A new auto course is active on the first request, an archived auto course enrols nobody, and the course-aware context draws a missing bird. A save removes only its own setup's queued starter run and that run's grading copy, `latest` reads the newest result of the newest complete starter run, and the reason a starter did not run falls back to a fixed sentence when the text has no non-blank first line. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 105).** New tests check the Racket pattern-family renderer and the MCP validation watch. A Racket case with no label is named from the function and the key, a line break in a label stays on the `; Test:` line, a name that is not an identifier renders the backstop name, the input line names each argument, the section and family variables are defined after the `require` line, and the existence guard source is pinned. The validation watch emits each phase once with its fraction, takes its phase from the submission row, stops at `no-runner`, and waits to its deadline for an assignment it cannot read. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 106).** New tests check the leaderboard repair and the return-type-check renderer. The repair reads every result of a submission, reads only passed builds of student submissions of its own assignment, leaves a per-group board alone, and breaks a tie on the submission time and then on the submission ID. The Python renderer declares the family variables before the arguments and marks a call with no arguments, the C++ and Java renderers escape a quote in the type name, and the Python renderer escapes it in the `expected_type_name` line. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 107).** New tests check the error page middleware and the modern MCP transport. A `/worker/` route gets the JSON error body, the JSON body escapes a quote and a backslash, an error that is not an abort error is a 500 with the fixed friendly reason, only a 403 is a CSRF rejection, a machine client keeps the CSRF reason, and the error page links back to a same-origin referer. Each named status has its own error title and default reason, the referer origin includes its port, and a referer to the failing page gets no link. The mirrored MCP name comes from the field of its method, prompts/get needs a matching name header, a header value without the whole base64 sentinel passes through, a scope denial is a 403 in both eras, and a missing client capability is a 400 in the modern era only. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 108).** New tests check the class record recompute and the LTI identity resolver. Fastest breaks a tie on time by the submit time, fewest attempts goes to the smaller attempt number, fastest alone still gets a holder, a result with no readable time never holds fastest, a submission with no submit time is never first to solve, a validation run holds no record, and the record and its metric follow the latest result. A platform with no trust setting is not trusted, a launch never claims a non-LTI account that holds its opaque name, one account links on two trusted platforms, a created account has the launch profile and no password, the opaque name has a fixed value, and the trusted username is trimmed of all whitespace. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 109).** New tests check the avatar store and the BrightSpace app credentials. A spec or handle save that fails returns the bird or handle already stored, a redraw retries after a lost race, and the handle, staff and roster reads use only the asked users. The app credentials remove the trailing slash and default the debounce to 90 seconds, a partial `PagingInfo` ends a Valence list, and an undecodable path is signed as it is. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 110).** New tests check the University of Waterloo important dates parser and the editor asset fast path. Each relevance keyword alone marks an event relevant, an escaped backslash in a summary becomes one backslash, and a date line that is not a date does not hide a later one. The fast path serves HEAD with the same cache policy as GET, refuses a POST, a directory and a traversal out of the public directory, decodes a percent-encoded name, accepts a public directory without a trailing slash, and keeps isolation off by default. The content-hash rule needs 7 or more lowercase hex characters in a bundle tree. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 111).** New tests check the day grouping that the activity timeline, the audit log and the alert firings share. The display zone is Toronto, days are cut and labelled in the given zone and not in the zone of the host, a label shows a one-digit day as one digit, and the day key is the calendar year, not the week-based year. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 112).** New tests check the request timing middleware and the staff gate of the instructor area. A request metric row carries the method, the status, the submission and the runner of its request. Each path gets its request kind. A thrown error is recorded with its own status, or 500. A slow request is timed in milliseconds, and the wait of a held poll is taken out of the duration when the handler returns and when it throws. The staff gate admits a TA, refuses a student and a user with no active course with 403, sends a page request with no session to the sign-in page and refuses an `/api/` request with no session with 401. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 113).** New tests check the wardrobe grant fingerprints and the best-so-far write. A student who is already in a full fingerprint map does not clear it, the default capacity keeps many students, and the application keeps one map for all requests. A best-so-far row for a deleted student is dropped without an error, and an equal run time or attempt count does not move a lower-wins class record. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 114).** New tests check the cross-origin isolation helpers on a response. The helper replaces an earlier value of each of the three isolation headers, so a response never carries two conflicting policies, and it adds `Vary: User-Agent` to a `Vary` the response already has, for every browser engine. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 115).** New tests check the MCP bearer verification and the MCP OAuth reaper. A request with no token gets a challenge that names no error, a token for another resource gets an `invalid_token` challenge, and a gate with no token authority fails as a server error. The reaper deletes a consumed authorization code or consent request before it expires, sweeps hourly and logs when a sweep is complete. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 116).** New tests check the security configuration and the course library state of the edit page's support files. Without an explicit setting, HTTPS is enforced only for a non-local mode with an `https` base URL in any letter case, and the session cookie is secure for either of the two. An explicit setting turns HTTPS on in local mode. A negative idle timeout disables the gate and the warning, and a warning of zero or less is no warning. A dataset row names the library entry with a link to its page, shows the pinned version, checks the scope box only for course scope and offers an update only for a newer version. A row whose dataset is gone is named by its slug. A grader-only CSV is not offered for promote. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 117).** New tests check the audit-log reaper and the data-export retention reaper. A `maxAge` of zero or less deletes nothing, the cutoff is exclusive, the audit log keeps 90 days by default and an export 72 hours, the audit-log monitor sweeps with the `maxAge` it was given, and each hourly monitor holds a two-hour leader lease. The audit-log sweep logs its cutoff, and the export sweep logs the number of rows it removed, warns with the path of a zip it could not delete, and logs nothing when no row expired. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 118).** New tests check the course purge and the assignment delete. The course purge removes the course awards of the course and keeps the awards and the enrollments of another course. The assignment delete returns no path for an empty notebook path, and it keeps the material that is attached to another assignment. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 119).** New tests check the session reaper and the submission retention counts. The reaper keeps a session for eight days by default, keeps a session that is exactly at the cutoff, and uses the age and time that its caller gives. The retention count includes only the courses that the caller names, gives an empty result for a course with no test setups, and a course becomes eligible for deletion exactly the retention days after it was archived. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 120).** New tests check the leaderboard repair queue and the CSRF token retrieval. A repair asked for while another repair runs is scheduled again, a failed repair leaves its retry to a repair asked for while it ran, and a queue made with no delays waits the default delays. Each header name that the CSRF package accepted carries the token, another header name does not, and a request with no token logs one `csrf_token_missing` warning with the method, the path, the content type and the content length. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 121).** New tests check the outbound reachability store and one page of the admin People list. The store keeps the newest 200 attempts, counts an attempt at the edge of the window, names a destination only for a failure inside the window, and keeps the newest success whatever its age. Two usernames that differ only in case keep the order of the username column, shows a search that matches nobody as one empty page, gives the positions of the last page, and reads a backslash in a search as text. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 122).** New tests check the course roster and the shared roster changes. The student set and the batched student map of a course hold only that course. An instructor's removal deletes only the named student's row in that course and records the student and the course. The last instructor cannot remove themself, and may choose the instructor role again without a refusal. A role change and a staff invite record the course, the new role and, for an invite, the door that made it. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 123).** New tests check the achievement award store and the stale data export reaper. The store reads only the user's own awards, oldest first. An award of another user or of another level does not stop a write, and the delete keeps the other levels and deletes nothing for an empty list. A database error that is not a conflict is thrown, and the logging wrapper logs it with the test setup IDs. The reaper fails a row at the exact cutoff, sets the completion time to the given time, puts the age in rounded minutes in the reason, counts each failed row and logs each one with its user in the metadata. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 124).** New tests check the course sections and the web capture of assignment versions. The first section of a course is number 1, and the sections of another course do not change this. A section delete counts only the assignments of that section. A move reports the section it moved the assignment into. The capture middleware records a version for each 2xx response, records nothing for a response outside 2xx, and clears its list in both cases. A web version is labelled with the route pattern. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 125).** New tests check the health-alert notifiers and the content attachment store. A webhook page is posted as JSON to the trimmed URL, http and https are taken in any case, another scheme is refused before any request, only a 2xx answer is a delivery, and a page without a webhook is logged. Only the database and outbound-network rules are critical, and each rule has its own readable label. Each hosted file type is accepted in any case, a name is trimmed, a file of exactly 25 MB is accepted, the stored label is trimmed and a blank one is dropped, and removing one attachment keeps the others. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 126).** New tests check the editor isolation middleware and the LMS grade-push fan-out. A grading worker requested with its `?v=` cache-buster gets COEP, and a path that only starts like `/jupyterlite` does not. A new result queues its student for the LTI AGS push, and a class-goal bonus that freezes at the deadline queues the class for the AGS push. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 127).** New tests check the Schedule of Classes fetcher and its bundled intermediate certificate. The fetcher refuses an address off the Schedule of Classes host before any connection. Its client follows no redirect, sets a connect and a read timeout, uses the outbound proxy only when one is set, adds the bundled intermediate to the system trust roots without replacing them, and keeps full verification. The bundled PEM is one certificate with the fingerprint and end of validity that its header names. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 128).** New tests check the database profile snapshot and the supervised child process. Each MCP pool state says whether a dedicated pool is configured and whether it is on its own role. The major version is the version number over 10,000. A full reading has a fingerprint with its locale provider, and a reading with one tracked value missing has no fingerprint and names that value. The supervised process sends SIGINT to a child that ignores only TERM, gives a child more than a second to finish after TERM, and creates its log for the owner only. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 129).** New tests check the shared core of the create-script and delete-script routes. A new Python test gets the assignment-scope variables before it is written to the zip. A caller that sends `isTest` or a tier decides whether the file is a test, and a file without an extension is classified by its shebang. No points means 1 point, and negative points become 0, in the reply and in the manifest entry. A refused delete names each script that depends on the file. No behaviour changes.

### Changed

- **Mutation batch 130 (APIServer).** New tests in `DeleteSupportFileDependentsTests` call `deleteFileFromSetup` directly. They check each refusal (a file not in the setup, a generated file, a file attached from the course library), the removal of a suite entry, and the cleared-mark result. No product code changed.

### Changed

- **Tests for APIServer mutation survivors (batch 26).** New tests pin which submissions the student dashboard grade and the instructor roster read: the best grade of a student counts only that student's own student runs on the requested setups, and the roster best grade ignores a validation run and a run on another setup. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 27).** New tests pin the grades export fold: the best grade per student and setup counts only student runs of the requested students and setups, takes the best row of each kind, keeps a legacy best of 0, and reads a full mark in the grade columns beside a legacy row. Two new fold cases pin the full-mark tolerance and the full-mark test when the total points are 0. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 28).** New tests pin the course access gates. A TA or an instructor of a course is staff there, and staff of a different course is not. The submission staff gate uses the course of the submission's own test setup. An instructor of a live course is staff anywhere. The visible course list holds only the caller's own enrollments. Only another instructor of the same course stops the removal of the last instructor. Only an enrollment of the same user in the same course makes the enrollment request a no-op. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 29).** New tests pin the side effects of a stored result. The ingest effects give the worker's match reports to the round robin only for a build that passed. A leaderboard write that fails at ingest schedules a repair of that board, and a write that lands schedules none. A validation variant result changes only its own variant row. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 30).** New tests pin the bulk enrollment by username and the pre-enrollment claim at sign-in. An enrollment or a pending row in a different course does not count as "already enrolled". The refused names come back sorted. The claim at sign-in names only the courses that it newly enrolled the user in. A username is at most 64 characters, and the allowed characters include `@` and `+`. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 31).** New tests check the wardrobe store. Another student's graded work, stored items and achievement labels do not count for a student. The grant fingerprint of the result page ignores validation runs. It also ignores assignments that the student did not submit to. It carries the newest receipt time. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 32).** New tests check the secret-reveal token store. A classmate's spend does not reveal secret results for a student. A spend on one assignment is not a spend on another. A staff re-grant for another student or another assignment does not give a token back. A spend that the database refuses throws an error. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 33).** New tests check the class records. A record in one assignment does not stop a student from holding the same record in another assignment. A faster run takes Speed Champion, and more attempts do not take Minimalist. A champion or tournament winner record moves only in its own assignment, with the new submission, and does not change the Pathfinder holder. A record that the author disabled is not awarded. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 34).** New tests check the lab times from UW's Schedule of Classes. A read of one group set does not remove or change the times of another set. Each meeting keeps its place from the page. A read that succeeds clears the last failure. A section that is no longer listed clears the class number and the times of its group. A failure is recorded on its own set only, with its own reason. The daily refresh does not read an archived course or a course with no term. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 35).** New tests check the runner claim path. A claim skips a row that another claim holds and does not wait for it. The held-poll count sees only pending rows and stops at its limit. The retest group fills only the part of the scan limit that both fresh pages left. Each candidate group reads only its own pending rows, in priority order. A starter run with a missing setup fails like a solution run. A walk that claims nothing reports a blocked job only when the caller asks. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 36).** New tests check the claim walk and the stuck-job reaper. A walk loads the requirements of one setup once, and loads them again for another setup. A setup that the runner cannot grade does not block a job of another setup behind it. A walk that claims nothing reports only the first blocked job, once. A targeted job that another runner claims after the wait is logged. The reaper puts back only assigned jobs, includes a job that is exactly at its limit, ignores finished matches when it extends the limit, and logs each job it puts back. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 37).** New tests check how a bare course code picks one offering, and the watcher that wakes held runner polls. A bare code takes the viewer's own offering, not an offering another user is enrolled in, and the newest term when the viewer is in none of them. The watcher wakes a held poll only when the pending count rises, compares each count with the one before it, takes its first count when the wait begins, stops when no poll is held, starts again for the next poll, and `close()` returns only after its last count. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 38).** New tests check the gate in front of result ingest and the search for an assignment's reference solution. Each runner report gets the stale-claim reason that its row and its report give: a row with no claim time or no runner is not claimed, an empty runner id counts as no runner id, and a wrong claim token is an earlier claim. The solution search uses the newest validation run of the setup, skips an empty file in every source, and keeps its fixed order whatever order a caller gives. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 39).** New tests check two authoring checks. The missing-data-file check matches a file extension in any case, does not report an absolute path, names the file in its fix, treats a binary or append mode and a capitalized writer such as `ExcelWriter` as a write, ignores a read of a file that a later cell writes, and reads the write test per line. The never-awarded check reports a test-passes condition with no target, reports each dangling condition, reports a class goal with a dangling test once, and reports an unevaluable union goal for its shape only. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 40).** New tests check the attempt history that a result-page celebration compares against, and the fingerprint that lets a live board refresh answer 304. The history reads only the student's own student submissions to the same setup, finds the previous attempt in any input order, and takes the newest worker result of an attempt, or else its newest result. The fingerprint reads only its own board or lab group, rounds only the last bits of the metric sum, and counts the setup's submissions and the course's enrollments for staff. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 41).** New tests check the walk that counts a student's files for the editor storage quota. It leaves out a protected file in a folder of the setup by its whole path, it counts files at every depth that are not protected, and it counts a user folder reached through a linked parent folder as it counts the real folder. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 42).** New tests check the MCP execution time-limit range and the assignment type change. The range is pinned at 1 to 600 seconds, its text is "1–600", and each per-test override field is an integer. A type change records the previous and the new type and the door it came through, records "none" for a row that stores no type, and writes no audit record when the type does not change. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 43).** New tests check the student guide cache: a hit inside the lifetime, a rebuild at the lifetime, and the eviction of the least recently used entry past the limit. New tests also check the private support folder that a personalization expression reads for a per-student dataset: no folder without a dataset, a link for each other file, a file for each slice, no write outside the folder, and the shared folder when the private folder cannot be made. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 44).** New tests pin the capped UTF-8 reader of the MCP file-read tools: content of exactly the cap is not truncated, a cut inside a 4-byte character backs off 3 bytes, and a fault 4 bytes before the cut gives no text. A test also pins the `maxBytes` schema text. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 45).** New tests check the MCP list cursor and the `timing.margin` authoring check. A cursor with a negative offset or a prefix other than `offset:` is refused. The timing check reads a test's own time limit before the assignment's, reports only a solution that uses more than half of the limit, rounds the time it reports to one decimal and the limit it suggests up to a whole second, and names a test that has no name by its script. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 46).** New tests check the tracked database configuration: the key, label and text of each field, a label in a sentence, no change for a value that was not tracked, and the audit record of two changes. New tests also check the sweep lease: a lease is free at the moment it expires, a first claim stores its expiry one lifetime ahead, a first claim that loses the insert race reads the winner's row, and a failed insert with no row throws. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 47).** New tests pin how the MCP server reads the per-request `_meta` of the modern protocol: the spec key names, and that a protocol version or client info of the wrong JSON type reads as absent. A test also pins the order, the text and the fix of the `personalization.expressionError` authoring finding. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 48).** New tests pin the `validation.variantFailed` authoring finding: a pending variant is not reported, and an outcome that errors or times out is listed as failing. A test also pins the `starter.errorsInsteadOfFails` finding: several erroring tests share one finding, and a test with no name is named by its script. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 49).** New tests check which files of a student working copy the editor drive protects. The protected set of a setup is its delivered files; a setup that does not exist or does not decode protects nothing. The path rule ignores case on both sides, matches only whole path segments, and protects a path below a submission record. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 50).** New tests check the `activity.noMetric` and `starter.didNotRun` authoring checks. Each finding is a warning about the assignment, with the activity name or the reason in its message and a suggested fix. `activity.noMetric` stays quiet for an activity that does not rank on a leaderboard, for a run with no outcomes, and for a run in which one test reports a metric. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 51).** New tests check the `points.zeroPoints` and `points.noGradedTest` authoring checks. A zero-point test is reported with its consequence and a suggested fix. A suite where every test is worth 0 points is reported once, as an assignment-level warning with a fix. An empty suite, or a suite with one graded test, is not reported. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 52).** New tests check the `manifest.incoherent` authoring check and the join that the starter checks share. The coherence check reports every rule that the manifest breaks, in order, including the rules of the declared assignment type. A graded test that the solution did not pass, or did not run, is not reported as a starter error. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 53).** New tests check the `tiers.noPublicTest` and `starter.passesGradedTest` authoring checks. A suite with no public test is reported at the assignment, with a message that states the consequence. A graded test that passes on the starter is reported by its name, its points, its check id, its severity and a suggested fix. A test that errors, times out or has no outcome on the starter is not reported. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 54).** New tests check the outbound proxy setting. A proxy address with a port and an empty host is refused. A trailing newline in `OUTBOUND_HTTP_PROXY` is trimmed before the address is parsed. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 55).** New tests check the two middlewares that set cross-origin isolation and long-lived caching. The notebook, workbench and validate pages are isolated only on their own route shapes, a query string does not hide them, and the workbench is not isolated when isolation is off. A versioned asset is cached for a year on a `HEAD` request and on a `304` answer, but not on a `POST` or an error, and the asset extension check ignores case. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 56).** New tests check `MCPEnumProse` and the `ValidationVariant` row. The MCP enum parser accepts a wire token only when it matches a case exactly: it does not fold case, trim spaces or read an empty string as absent, and an optional argument that is present but wrong is refused with the same message. A new variant row keeps the values it was given and starts pending, and its verdict words stay "pending", "passed" and "failed". No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 57).** New tests check the GitHub App JWT and the GitHub transport. The JWT's `iat` is back-dated by the clock skew, its `exp` is one lifetime after now, and an expired token does not verify. A send through the transport keeps the method, the headers and the body that it is given, and sets the call timeout. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 58).** New tests check the CSRF middleware and the session idle timeout. HEAD and OPTIONS requests need no CSRF token. Each token has a new 16-digit salt and a 64-digit digest, and a token that is shorter or longer than the real token is refused. An idle browser request destroys the stored session, sets the re-authentication marker (`Secure` when the session cookie is) and writes one audit row with the user and both durations. A negative timeout disables the gate. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 59).** New tests check the two middlewares that serve the editor bundle. The cache middleware gives its policy to a HEAD request and to a 304 revalidation, and gives none to a POST, to a 206 range response or to a response that already has a Cache-Control. Its content-hash test now covers each cacheable extension, an extension in upper case, and names with no hash, a short hash or a hash that is not hex. The brotli middleware finds a copy when the public directory has no trailing slash and when the name is percent-encoded, serves a copy with no known media type as binary, does not serve a directory or a POST, and reads the `q` parameter in any case and after other parameters. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 60).** New tests check the stray-tab page of `JupyterLiteAppIndexMiddleware` and the scan-mode seatbelt. Every JupyterLite app directory gets the self-closing page, as uncached HTML with the script that the CSP hash admits. A HEAD request gets the page, a POST passes through, and the path is matched after percent-decoding. In scan mode, a GET on a gated path passes through, and a blocked POST sends `Retry-After`, a JSON body and a log line. Each gated path, and a set of paths that are not gated, is checked directly. Scan mode is off unless `SCAN_MODE` turns it on. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 61).** New tests check the live board ETag and the class activity page gate. Text that moves between two parts of the tag changes the tag, and a tag with no build given uses the version of this server. Each 404 of the activity gate names the resource of the page. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 62).** A new test checks the grade fields of a collection blob. A blob with a total but no earned points falls back to the pass counts for its percent and its export points. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 63).** New tests check the in-memory hot-path request counts and the per-course authoring voice of the content MCP server. A status of 400 is an error and 399 is not. The window is the 60 minutes that end at the minute of `now`, a minute starts on its whole minute, a late request outside the window counts only since start, and a new minute removes only the minutes outside the window. The composed `initialize` instructions are the house text, the header and each customized course in order; a course with a term is named by its URL key; and an unknown account gets no guidance when other accounts have some. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 64).** New tests check the instructor coverage section of a contribution assignment and the URL that sends an instructor back to the new-assignment form. Each covered row names its own finder, also when two students found different items. Every value in the bounce URL is percent-encoded, not only the title. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 65).** New tests check the values behind the course form fields and the sentences of the GitHub organization binding failures. A course form keeps the ID prefix, code, name, refusal and focus that it was given, and by default it shows no refusal and takes no focus. Each binding failure shows its own sentence. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 66).** New tests check the MCP principal on a request and the staged-upload row. Each surface's principal keeps its acting OAuth client, and setting a surface's principal to nil clears that slot only. A new upload row keeps every value it is made with. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 67).** New tests check the GitHub submit failures and the LTI launch claims. Each GitHub submit failure shows its own sentence and keeps the query value that the submit page reads back. A launch token decodes its `nbf`, `azp`, deep-linking, AGS and NRPS claims, the time limits are the documented 60 seconds of clock skew and five minutes of age, and signature-time verification refuses an expired token but allows the skew. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 68).** New tests check the LTI tool key and the LTI service-host rule. A generated tool key has a 2048-bit modulus, and `verify` accepts the key's own unexpired token and refuses a token that another key signed or that has expired. A URL with an empty host has no host, the scheme is compared without case, and plain `http` is accepted on each registered loopback address. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 69).** New tests check how the GitHub App permissions are read and how the account-link request is made. The App is read with a JWT that the App's own key signed for the App's own ID. A read that GitHub refuses gives no permissions and is logged as a warning with its error. The link callback drops every trailing slash of the base URL and keeps its path, an empty base URL gives no callback, and the authorize page is an HTTPS page. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 70).** New tests check that `set_time_limit` refuses an account that is a student in the course, also when it is staff in another course, and that the tool is declared an idempotent write that destroys nothing. A new test checks that `list_courses` returns every enrolled course with its own name, and that a read-only grant may call it. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 71).** New tests check two content MCP tools. `set_grading_mode` trims whitespace around the mode before it parses and writes it, so the manifest and the reply carry the bare value. `get_global_inputs` is a read tool: a TA of the course reads the global inputs through the read gate, not the instructor-level write gate. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 72).** New tests check the full OAuth discovery documents of the MCP server, field by field, and the admin MCP transport. The admin endpoint refuses a request without a principal and a DELETE request, gives the dispatcher the principal's own scopes, and audits each tool call with the token subject and the agent name. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 73).** New tests check the `get_notebook` MCP tool and the shared content-tool defaults. The tool output agrees with its advertised schema, a missing notebook is an invalid argument, and a stored notebook that is not JSON is an execution failure. A content tool is annotated read-only only when it needs no write scope, and the type-erased tool keeps every field that it is given. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 74).** New tests check the personalization seed store and the version-capture scope. A pair that has a seed costs one read and no INSERT. An INSERT that fails with no winner to read back throws and stores nothing. A seed is 64 hex characters, and each byte is drawn on its own. The capture scope keeps one entry per setup, still registers a setup whose baseline fails and logs that failure, and snapshots every registered setup with the caller's actor. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 75).** New tests check the vanity URL routes and the course loaders. The `/notebook` and `/leaderboard` suffixes redirect to their own pages. An admin with no enrollment resolves a vanity URL. A slug of another course, and a closed assignment for a student, give 404. `vanityPath` encodes each segment. The course and section loaders admit a role at the given floor. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 76).** New tests check the admin MCP dispatcher and the user-activity middleware. The admin `server/discover` result advertises tools only and the admin instructions, `notifications/initialized` with an id gets an empty result, `initialize` echoes a supported legacy version and logs the admin label and the client, and every answer carries the request id. A first visit stamps `last_seen_at` on the caller only, a visit inside the debounce window writes nothing, and activity events skip background polls and keep one row per throttle window with the role. The shared `PassthroughResponder` test helper moved to `TestRequests.swift`. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 77).** New tests check the BrightSpace credential store and the background work owner. A save or clear of the global identity leaves the instructor identities. A saved row keeps who captured it. Saves of one scope that run at the same time all succeed and leave one row. The shutdown drain cancels the work it waits for, and it refuses new work from its start. The application keeps the owner that boot sets. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 78).** New tests check the JSON column encoding and the async middleware group. The stored text sorts the keys of a type that declares them out of order, keeps text outside ASCII as UTF-8, stays compact with slashes escaped, and is an empty array for a value that does not encode. A member of a middleware group that passes on a new request gives that request to the later members and to the handler, as it does when each member is registered alone. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 79).** New tests check the admin metrics-card cache and the storage-usage cache. A call with no time is a call at the current time, the application keeps one cache of each kind with a 60-second TTL, and a cache assigned to the application replaces it. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 80).** New tests check the GitHub App secrets file and the visibility audit row. An empty secrets file loads as nil, a file that does not decode throws, and a write that the file system refuses throws `secretsNotWritten` and leaves no file. A visibility change that is not a side effect of another action records no `reason` key. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 81).** New tests check the class-record recompute queue and the dataset materialization cache. Sequential calls each run their work before `run` returns, a call that arrives while a run is queued joins that run and returns after it, a call that arrives after the queued run starts waits for it, and a call for another assignment runs while a run for the first is held. A cache record is current only for its own user, setup and fingerprint, a later record replaces it, and the application keeps one cache that an assigned cache replaces. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 82).** New tests check the session driver that skips a write for an unchanged session, and the boot guard that refuses a legacy migration namespace. The driver returns the session id that the wrapped driver gives on create and on a write, and it sends a delete to the wrapped driver. The guard counts every legacy row, names the smallest legacy name as its example, and passes on a database that has no migration table. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 83).** New tests check the webhook signature and the repository name parser of the GitHub integration. The signature header matches the example in the GitHub documentation. An empty secret, a prefix other than `sha256=` and a MAC of the wrong length are refused. The repository name accepts an `http://` URL, a URL in upper case, a `.GIT` suffix and a name of 100 characters, and it refuses a doubled URL prefix, an empty name, a non-ASCII letter and a name of 101 characters. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 84).** New tests check the course-code syntax rule and the deploy modes. The message for a refused course code names each refused character and both dot codes. Each deploy-mode radio on the admin Deployment page shows the name and the summary of its own mode, and its value is the word that the deploy daemon reads. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 85).** New tests check the LTI launch failures and the AGS score body. Each launch failure has its HTTP status, two failures share an error sentence only when their advice is the same, and the log line names the rule and its detail. A graded score is complete, and a graded or a clearing score names the student and carries the time it was given, with fractional seconds. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 86).** New tests pin how the editor's CSP hash derivation reads a `<script>` tag's `type` attribute (case, quotes, whitespace), how it walks the vendored tree (hidden folders, non-HTML files, an unreadable entry, sorted output), and that the runner wasm middleware replaces the static-file headers instead of adding to them, only under `/runner-wasm/`. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 87).** New tests check the OIDC ID token claims and the MCP access token claims. A claim lookup reads each declared claim and keeps only undeclared string claims as extras, an encoded token keeps every claim, an issue time at the clock-skew limit is accepted and one second later is refused, and an empty expected nonce is refused. An MCP token's scopes drop empty parts and are empty without a `scope` claim, and the client and agent names use their snake-case claim names. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 88).** New tests check the per-IP limit in front of the back-channel MCP OAuth endpoints, and the writer of secret files. The limit refuses the POST after the cap with 429, `Retry-After: 60` and `Cache-Control: no-store`, lets other methods through without a count, keeps its counter apart from the login limit, uses a one-minute window, and reads `X-Forwarded-For` only when it is trusted. `loadOrCreateText` returns a stored secret without a change. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 89).** New tests check the instructor's suite outline and the text of each course dataset error. A suite section with no test stays in the outline, a test whose section was deleted goes to the group for no section, the totals count the checks and add up their points, and a family test names its kind and its family. Each dataset error shows its own values in its text. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 90).** New tests check the browser-kernel inventories and the errors of the UW Schedule of Classes lookup. The Lua and Octave guards each load their own kernel's inventory, and a missing index for one language does not stop the next language from loading. A course without a term or with an unreadable code is not a page change, a time that cannot be read is summarized as a page change, and each log description keeps its detail. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 91).** New tests check the shared MCP tools/call and tools/list code through a stub surface. A successful call runs the admit, before, tool, after and finish steps in that order, a refused admission runs no later step, and a missing scope, an unknown tool or a call with no name runs no step. A tool error is a result with `isError: true`, any other error is an internal error that is logged, and `finish` gets the outcome of each. Each tool error maps to its own audit outcome. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 92).** A new test pins the default limits on the editor's contents write routes: an app that sets no limits allows 25 MiB of files per student and 240 writes a minute per user. The existing tests already killed every hand mutant of `MultipartFileList`. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 93).** New tests check the dataset-spec change that the web `PUT /datasets` routes and MCP `set_dataset` share, and the source of the Racket personalization driver. A whole-file library sample is stored with no sample, in spec order, for a whole-array change and for a one-file change, a removal normalizes nothing, and a one-file edit keeps the library attachment beside it. The Racket driver binds `seed`, each static variable and each expression result through the identifier check, embeds expression text and support file names as string literals, writes the support and static blocks only when they have content, and closes every bracket and string. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 94).** New tests check the LTI client assertion and the GitHub submission access layer. The assertion is issued at the given time, expires five minutes after it, has its own `jti` and does not verify when it is expired. The access layer resolves the caller's own account link and course repository, makes the token for the installation that a lookup by account ID found, lists repositories by name without regard to case and branches in order, reports a missing commit as `commitNotFound` and a transport error as `githubFailed`, asks for the tarball with the tar cap, and escapes the App slug in the install link. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 95).** New tests check the LEARN org-unit binding and the registered GitHub App. A rebind clears the old org-unit name, a failed lookup keeps the transport's description, and auto-map stays in its course and fills an empty mapping. A registered App state carries its App, an unreadable secrets file is not reported as missing, the admin page names it, and `resolve` logs an unusable file at error level with its path and problem. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 96).** New tests check the student notebook guide and the LEARN roster-readiness sweep. A suite section with no test stays a task, a heading that the solution does not have gives no anchor, an ambiguous script anchor says so, a passing or skipped check has no detail and no hint, and only a public outcome sets a check's result, by stem or by filename. The sweep adds the changes of each course, does not classify course staff, counts a new reason as a change, and a monitor tick reads the classlist of a connected course. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 97).** New tests check the GitHub account-linking client and the staged MCP uploads. The client revokes the user token with the App's credentials after each outcome, keeps the outcome when the revoke fails, asks the token endpoint for JSON as Chickadee, refuses a token or an installation list in an answer that is not 200, and names GitHub's status when a revoke is refused. `begin` deletes expired uploads at the time it is given before it counts, the PUT reports and stores the size and digest, a second PUT is refused before its body is checked, `load` accepts an upload id with whitespace around it, and the staged text refuses bytes that are not UTF-8. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 98).** New tests check the BrightSpace sync types and the MCP achievement signal prose. The 120-character body limit is pinned, a grade object without its optional fields keeps them nil, and a Valence paged envelope with both lists uses `Items`. The units clause joins its phrases with semicolons and states the unit of four signals, and the course units clause describes the course signals only. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 99).** New tests check the Lua pattern-family renderer and the lab group that a per-group leaderboard shows. The type aliases `double`, `array` and `nil` map to their predicates, the `input:` line separates the arguments with ", ", the expected value is a named per-student binding only when a name is given, and section variables come before the family's. A student sees the session that they joined last, a removed join no longer decides the group, and only the student's latest row of this activity picks a ranked group. Staff in no group read the first group, a student's page shows when their lab meets, and the board refreshes only while the session is open. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 131).** New tests check the periodic sweep monitor and the audit logger. The sweep lease lasts twice the clamped interval with a two-minute floor, the loop ticks again after the interval, a stopped monitor starts again, and the shutdown hook waits for the running sweep. A new `AuditLoggerTests` suite reads back each column of an audit row, the actor and username overrides, the course scope, both failure paths, the metadata merge, and the keys of the dataset and assignment helpers. No behaviour changes.

### Changed

- **Mutation batch 132 (APIServer).** `StudentWorkDeletionCoverageTests` now checks that the assignment delete and the course purge keep every row of another course, in every table that has a setup, submission, assignment or course key column. New tests check the author's server-drive draft: a save backs up a draft that it rewrites, makes no backup of a draft that already holds the save, and records the draft as in sync; a page load keeps linking an earlier backup, and the draft opens beside the support files and datasets. `AuthoringDraftFilesTests` checks that `language_info` and an added `metadata` object are not edits. No product code changed.

### Changed

- **Mutation batch 133 (APIServer).** New tests pin `JupyterLiteConfigFlagMiddleware` (only a GET of a config under `/jupyterlite/` with no `..` in the path is rewritten; the rewritten config is JSON with `no-cache`; a public directory without a trailing slash resolves; each injected change alone makes a rewrite; WebKit removes only the service-worker manager) and `StaffProvisioning` (the placeholder rule for each sign-in mode, the `staffError` messages, and the audit entries of a placeholder and of an existing account). No product code changed.

### Changed

- **Tests for APIServer mutation survivors (batch 134).** New tests check the sessions of per-group class activities and the wardrobe rewards of assignment achievements. A second End and the end of every open session keep an earlier end time, a reopen records who started it and their network, a screen with no network keeps the one on record, a stored flag on a kind that cannot run per group does not make it run per group, the sessions of another assignment are not this one's, and a submission is placed by its own time. Only an individual item achievement that the submission meets is earned, and the standings and the prior grade reach its conditions. A grant stores the award for this student and setup with the submission, name and detail, a held item still earns the award, and each achievement of one grant gives its own item. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 135).** New tests check the assignment version snapshot and its blob store. The snapshot digest and the stored file map do not depend on dictionary order, and a renamed file changes the digest. A missing starter notebook gives a snapshot with no notebook. The blob root is under `versions/blobs/` with or without a trailing slash. Garbage collection deletes a blob exactly at the end of the grace window, and deletes a stray temp file. No product code changed.

### Changed

- **Mutation batch 136 (APIServer).** New tests for the GitHub submit page (`GitHubSubmitContext.swift`) and for hatches (`AvatarStore+Hatch.swift`). They check that the attempt chip counts only the caller's submissions to this assignment, that the deadline chip shows a later personal extension, that the only repository and its default branch are chosen without a query, that the starter note ignores case on both sides and does not show in course-repository mode, that the commit link escapes each path segment, and that the hatch status, the hatch slots, a stale user copy and the backdrop on a go back behave as documented. No product code changed.

### Changed

- **Mutation batch 137 (APIServer).** `CourseDatasetBundleTests` now checks that a bundled course dataset library carries every field and that an import stores each one again: the trimmed prose, the newest version as the current one, and the bytes in the import's blob store. New tests check each refusal of a library that cannot be stored (no version, a version number below 1, a version over the size limit, a bad slug, a bad name, a bad filename, bytes of another size), and that a version of exactly the size limit is stored. `CourseDatasetLifecycleTests` checks that a course clone copies the description, the licence, the format and each version's filename, size and row count. No product code changed.

### Changed

- **Mutation batch 138 (APIServer).** `SectionInputsServiceValidationTests` now checks more of `SectionInputsService`: a repeated literal name is refused; a name that a global expression or another section's literal uses is refused; `current` reads the section that its id names; a save writes only the named section; and the save-time evaluation sees the global literals, the section's own literals and the setup's support modules. The section case of `MCPSeedMainPoolTests` now uses a manifest that declares a language and has the section, so the save reaches the seed step; before, it was refused earlier and did not test the seed pool. No product code changed.

### Changed

- **Tests for APIServer mutation survivors (batch 139).** New tests check the course clone service. A clone copies the fields of a content item, the order of each section, and gives an assignment with no order its place in the list. A lecture notebook gets its own copy of its setup in the new course. When the clone fails after it copied a lecture setup, it removes the copied files. No product code changed.

### Changed

- **Mutation batch 140 (APIServer).** `GlobalInputsServiceValidationTests` now checks more of `GlobalInputsService`: a full save checks names with the declared language, refuses a name that any section uses, and scans the starter notebook with the section names; literal values save without a declared language; and the save-time evaluation sees the global literals and the setup's support modules, and refuses an expression on an assignment that declares no language. The global case of `MCPSeedMainPoolTests` now uses a manifest that declares a language, so the save reaches the seed step; before, it was refused earlier and did not test the seed pool. No product code changed.

### Changed

- **Tests for APIServer mutation survivors (batch 141).** Two new tests check the zip phase of the pattern-family apply. A data-frame notebook check writes its script and its expected-CSV sidecar, a re-apply that keeps the check deletes neither file, and a re-apply that removes the check deletes both. A hand-written script in the authored items goes into the zip with the global inputs inlined. No behaviour changes.

### Changed

- **Tests for APIServer mutation survivors (batch 142).** New tests check the script that `renderNotebookCheck` makes for a notebook check. The expected CSV of a data-frame or series check is a sidecar file in Python and R, and the list of generated files names it after the script. A time limit of zero or less becomes "inherit the default". The failure-detail setting and the name of the check go onto the script unchanged. No product code changed.

### Changed

- **Tests: the variable-equality renderers.** Mutation batch 143 covered `PatternFamilyRenderer+VariableEquality.swift`. New tests pin the placeholder name that four languages render for a case with no name, the escaping of the name in the Python literal, and the Racket name and message sanitizing. No product code changed.

### Changed

- **Mutation batch 144: the Python boundary-equality blocks.** Two tests in `PatternFamilyRendererTests` pin the parts of a generated `boundaryEquality` script that the golden does not reach: the order of the per-student preamble, the section and family variables and the arguments, and the comment for a function with no arguments. No product code changed.

### Changed

- **Mutation batch 145: the Python unordered-equality blocks.** Two tests in `PatternFamilyRendererTests` pin the parts of a generated `unorderedEquality` script that the golden does not reach: the order of the per-student preamble, the section and family variables and the arguments, a per-student `expected`, and the comment for a function with no arguments. No product code changed.

### Changed

- **Mutation batch 146: the LTI platform key cache and the MCP token authority.** New tests in `LTIPlatformKeyCacheTests` pin the end of a key set's lifetime, a refetch exactly at the floor, a changed key-set URL, and the live fetch against a local server (a refused answer and a body over the cap each give their own `LTIServiceError`). New tests in `MCPTokenAuthorityTests` pin the `kid` in the token header, a JWK that alone verifies a minted token, and the times, scope order and attribution that `mint` writes. No product code changed.

### Changed

- **Mutation batch 147: the LEARN group sync after a first sign-in, and course repository access on GitHub.** New tests in `LearnGroupClaimSyncTests` pin the gate's wait, a cancelled wait, the second read of the course and its group set before the run, and the archived and empty-org-unit refusals. New tests in `GitHubCourseRepositoryTests` pin the template order, a failed invitation after the removal of an earlier account, and the course repositories that linking an account leaves alone. No product code changed.

### Changed

- **Mutation batch 148: the course achievement evaluator.** New tests in `CourseAchievementsTests` pin what the evaluator reads: a target counts only the assignments it names, an assignment of another course and the badge of another student count for nothing, a stored award stops a grant only when it is the student's own course-level award in this course, the staff Recompute reads each student's own rows and the visibility at its `now`, a row that another write stored first is skipped without a warning, and course deletion keeps assignment-level rows. No product code changed.

### Changed

- **Mutation batch 149: the `get_server_info` language capabilities.** Three tests in `MCPLanguageCoverageTests` pin the parts of each language's capability entry that no test read: the source extension, the interpreter, expression and `null` support, the sorted script extensions and kind lists, the exclusion reasons, and the language order. No product code changed.

### Changed

- **Mutation batch 150: the shared MCP dispatch code.** New tests in `MCPSurfaceTests` pin every field of a `tools/list` entry (and no key for an output schema or annotations that a tool does not have) and the exact shape of the `tools/call` success envelope. A new test in `MCPListPaginationTests` pins the message of each cursor refusal. New tests in `MCPModernProtocolTests` pin that the modern envelope adds the server title to a `_meta` that the result already carries, and keeps a server identity that is already there. A new test in `MCPDispatcherTests` pins the `initialize` log line for a client that names neither itself nor a revision. No product code changed.

### Changed

- **Mutation batch 151: the JSON-RPC framing types of the MCP endpoint.** New tests in `MCPCodecTests` pin that a request keeps its `params`, that a response echoes a string, number or null `id` in its own JSON type, the code and message of each standard JSON-RPC error, the code, message and data of the header mismatch, unsupported protocol version and insufficient scope errors, and the code of a missing client capability, and that the `text` of a tool result is compact JSON. No product code changed.

### Changed

- **Mutation batch 152: the MCP configuration.** New tests in `MCPConfigTests` pin how `MCPConfig.fromEnvironment` reads each of its 13 variables, the default of each field when no variable is set (the signing key goes in the work directory), the floor of 1 on the three OAuth limits, and the fallback for a value that does not parse. A new test pins that the memberwise init keeps each argument and that its defaults match the documented values. No product code changed.

### Changed

- **Mutation triage docs.** The survivor procedure now says to kill a survivor in the suite that already tests the type, as the maintenance rules say. The triage guide now says that Muter does not mutate SQL text, and how to apply hand mutants to such files.

### Changed

- **Tests for the 14 survivors of the 2026-12-22 mutation sweep (#3480).** A match job and a timed-out test now run end to end in `RunnerDaemonJobOutcomeTests`, which reads the runner's stage timings, its job events and the timed-out flag in the diagnostics. A new Core test pins how the FHIR data dictionary groups codes by system.

### Changed

- **Mutation triage: a check by hand uses the sweep's toolset.** `docs/mutation-triage.md` now tells you to build a hand mutant with `--toolset Tools/mutation/warnings-not-errors.json`. Without it, a mutant that only makes a warning does not compile, and the failed build looks like a kill. In the 2026-12-22 triage, 7 of 14 survivors gave this false kill.

### Changed

- **The nightly steward keeps parallel work items from colliding and from filling the disk.** Each work item uses its own scratch folder and deletes its `.build` when its pull request is open. Step 1 deletes old `.build` caches when the disk is low.

### Changed

- **The revendor check prints the files that differ to its log.** Before, only the job summary had the list, and the CLI and an agent cannot read a summary. A failure such as the one in #3594 can now be diagnosed from the log.

### Fixed

- **Test schemas that a killed test process left are reclaimed.** The pooled Postgres test schemas now carry their pool's creation time in their name, and each new pool drops the pool schemas that are more than 24 hours old. Before, a test process that was killed (as Muter does often) left about 100 tables per schema in a developer's long-lived test database. Schemas with the old name format are not dropped by code.

### Changed

- **A quota test no longer leaves files in the temporary folder.** The test that checks that the server's own files do not count toward the editor storage quota wrote its setup archive and its shared dataset next to its temporary folder, not in it, so each run left two files behind. They now go in the temporary folder and are removed with it. The test checks the same things. No behaviour changes.

### Changed

- **Swift package pins updated.** Thirteen pins in the root package move to their newest compatible releases: jwt-kit, swift-asn1, swift-certificates, swift-collections, swift-crypto, swift-http-structured-headers, swift-http-types, swift-log, swift-nio, swift-nio-extras, swift-nio-http2, swift-nio-ssl and swift-nio-transport-services (#3306).

### Changed

- **swift-syntax pin in `wasm/` updated.** swift-syntax moves from 603.0.2 to 604.0.0. Only the BridgeJS code generator and the BridgeJS macros of JavaScriptKit use it, at build time on the host. The bridge code that the generator writes is byte-identical with both versions (#3306).

### Fixed

- **A TA keeps a route out where the new-assignment form was.** On an empty course, the staff dashboard now shows a TA the "+ Add" menu for material. The LMS content picker links to the new-assignment form only for a launching user who may create an assignment, and tells a TA that a course instructor creates them.

### Fixed

- **`variable_equality` families render the variable name in C++, Racket and Java.** These three renderers read the name from the family's `function`, which MCP `create_pattern_family` tells agents to omit and the web editor sets to `_`, so the generated test named no variable, and the C++ and Java tests did not compile. All seven languages now read it from the case's first argument, through one helper. A Java case names a static field as a qualified `Class.field` (`Solution.threshold`); a Java family saved the old way (qualified `function`, bare argument) still saves and renders as before. Scripts already generated are not re-rendered: save the suite again to regenerate them.

### Fixed

- **The editor kernel no longer stalls at "starting" when a native `Atomics.waitAsync` answers at once (#3437).** On Chromium and Firefox, the xeus extension's wait helper could get a result without a promise when the kernel worker answered first, and the boot failed with `S(...).value.then is not a function`. A build patch now treats that result as already resolved. The xeus chunk cache-buster moves to `ck2`, so each browser fetches the patched chunks once.


## [0.6.93] - 2026-12-19

### Added

- **The MCP server is tested by outside implementations.** APITests now drives the live `/mcp` endpoint with the official Swift MCP SDK's client and runs the official MCP conformance suite against it, at both protocol eras, with an expected-failures baseline for each. The server keeps its own implementation; `docs/mcp-swift-sdk.md` records why and when to decide again.


## [0.6.92] - 2026-12-13

### Changed

- **Tests for APIServer mutation survivors (batch 25).** New tests pin how one student dashboard row is built: each action gate (Edit, Upload, Reset) reads its own inputs, any one action removes the dash from the Actions cell, a preview row is open for staff and closed for a student, only a closed row with an extension reads "extended", and a row opens at its open date. A new test also pins that a row shows only the class records that the student holds. No behaviour changes.


## [0.6.91] - 2026-12-13

### Changed

- **Tests for APIServer mutation survivors (batch 24).** New tests pin that the student dashboard warms the kernel of each open notebook assignment, in the order of the environment names, and warms none for a closed or upload-only assignment. They also pin that a closed draft stays listed only for the student whose participation row it is, and that the slip-day budget reads the student's own enrollment in the active course. No behaviour changes.


## [0.6.90] - 2026-12-13

### Fixed

- **The mutation report reads extension files.** `Tools/mutation/report.py` did not accept a `+` in a file name, so for a file such as `WebRoutes+IndexLoading.swift` no guard matched, and every real survivor was listed as a phantom with a score of 100%. The pattern now accepts `+` and `-`, and a self-test pins it.


## [0.6.89] - 2026-12-13

### Changed

- **Tests for APIServer mutation survivors (batch 23).** New tests pin that the submission gate reads a setup row that its caller holds only when the row has the same ID, and reads the database for any other ID. They also pin that `LectureNotebookService.setupIDs` returns the lecture setups of one course only. No behaviour changes.


## [0.6.88] - 2026-12-13

### Changed

- **Tests for APIServer mutation survivors (batch 22).** New tests pin that the result page's reveal gates (`studentRevealGates`) give the same release deadline and solution answer as their database forms, for each solution policy and each release-hold choice. They also pin that the deadline sweep closes a row whose override is NULL, and that a scheduled open that validation blocks logs one warning. No behaviour changes.


## [0.6.87] - 2026-12-13

### Fixed

- **The Health alerts status pill fits its column.** The "Not checked" pill broke over two lines on a wide screen. The status column now uses the wide count track. The visual baselines follow the intended changes of #3427 (points labels on the result page, "Not checked" on the alerts page).


## [0.6.86] - 2026-12-13

### Changed

- **Tests for APIServer mutation survivors (batch 21).** New tests pin that the support-file SSRF guard needs every octet of each blocked IPv4 range, embeds an IPv4 address only under `::ffff:0:0/96`, strips only a matched pair of brackets, and logs a refusal with the address in its `ip` metadata. They also pin that a pending student who signs in joins only an active group of a LEARN-synced set where they have no group yet. No behaviour changes.


## [0.6.85] - 2026-12-13

### Fixed

- **Plain error text in page scripts.** The notebook submit, upload and save,
  the multipart upload forms and the staff editors no longer show an HTTP
  status code, a parser or browser exception, or a raw response body when a
  request fails. They show the server's reason, or a sentence that says what
  to do, and log the status to the browser console
  (`ChickadeeUI.errorMessage`, UI audit #3424 finding 5).


## [0.6.84] - 2026-12-13

### Fixed

- **Fixes from the 2026-12 UI audit (#3424).** The notebook page shows the
  deadline in force for the student, extension included, through the shared
  due-date line. Every points label on a weighted result reads "earned /
  possible" ("0 / 2 pts" on a fail), 1-point tests included. The upload page
  of a closed assignment shows a warning and no form. A health-alert rule
  reads "Not checked" when alerting is off. Each date-and-time input says
  that times are in America/Toronto. Relative-time cells show a readable date
  before the script runs. The admin roster count matches the rows it lists.
  The validate buttons use one casing, the action column is "Actions" on
  every table, and the per-student page links "Back to Overview".


## [0.6.83] - 2026-12-13

### Changed

- **Tests for more coverage gaps.** New tests pin the per-student roster actions: a malformed or unknown student id is 404, a reset with no starter notebook is refused and keeps the working copy, and the history page shows only a student of the course. They pin the solution-reveal toggle: it is refused with no solution on file, and it saves both ways when a solution exists. They pin each notice on the instructor MCP tab, the editor notebook save (unknown setup, empty body, draft solution), the empty-suite refusal of the assignment save, three refusals of a library dataset update, a promote of a missing file and the store refusal of an earned wardrobe item. No behaviour changes.


## [0.6.82] - 2026-12-12

### Changed

- **Tests for APIServer mutation survivors (batch 20).** New tests pin that a slip-day claim state counts only the student's own unrefunded spends on the assignment, that a roster import makes its new groups in natural order, that removing a group deletes only its own pending placements (not those of other courses), and that groups with one sort order are listed by name. No behaviour changes.


## [0.6.81] - 2026-12-12

### Changed

- **Tests for APIServer mutation survivors (batch 19).** New tests pin that get_validation_result prefers the linked validation run over a newer one and never follows a link to a student submission, that list_reflections sorts its students by handle, that each assignment keeps its own AI-feedback rows and handles, that the one-by-one row fallback never returns the row of another student, that a feedback subject says whether the student has a submission, and that a notebook upload is read by its uploaded file name. No behaviour changes.


## [0.6.80] - 2026-12-12

### Changed

- **The nightly steward files its report early.** It files the night report when its production check ends, and edits it as the night goes on. A run that a usage limit cuts off still leaves a report.


## [0.6.79] - 2026-12-12

### Changed

- **Tests for more coverage gaps.** New tests pin the course GitHub page: an invalid organization name, a cancelled or malformed callback, a failed code exchange, a failed installation lookup (which still revokes the token) and the sentence of each notice. They pin the Datasets tab refusals: an empty file, an unknown format, a version with the same bytes, a published dataset that loses its licence, a dictionary for an unknown version and an incomplete FHIR dictionary form. They pin the AI feedback review: a save withdraws a release, empty or too long text is refused, and an unknown action or handle changes nothing. They pin the refusal to re-test a validation or tournament submission. No behaviour changes.


## [0.6.78] - 2026-12-12

### Changed

- **A build-only Dependabot bump no longer waits for a minor.** `dependabot-auto.yml` now treats an update as a contract change only when its files include a contract path, or when it already carries `minor-release`. Before, any bump to the extension or vendor lockfile was labelled, even when its rebuild left every shipped byte unchanged.


## [0.6.77] - 2026-12-11

### Changed

- **Tests for APIServer mutation survivors (batch 18).** New tests pin which wrong-code rows a wrong lab-session code deletes, that a Remove reads the removed student's own group membership and deletes only that student's composite tile, that a later join keeps the placement of the first join, that only an attached content item refuses the heading kind, that a new runner display name is written at once, and that a viewer already in a course is also enrolled in an auto course. No behaviour changes.


## [0.6.76] - 2026-12-11

### Changed

- **Tests for the APIServer mutation survivors of batch 17.** New tests pin the path of a GitHub commit file whose name is longer than the ustar name field, the end of a tar archive, the removal of the staging directory after a GitHub tarball is converted to a zip, the warning log of an LTI grade sync failure, and the log line of the LTI grade sync monitor. No behaviour changes.


## [0.6.75] - 2026-12-11

### Changed

- **Tests for APIServer mutation survivors (batch 16).** New tests pin the log line that a queued class corpus run writes, the newest-first order of a course timeline page that the page size cuts, the largest-first order of the per-assignment storage rows, the order of the dataset library storage rows (largest first, then by course key), the user ID order of the class corpus contributors, and which contribution and which holder a composite slot shows. No behaviour changes.


## [0.6.74] - 2026-12-11

### Changed

- **Tests for nine more coverage gaps.** New tests pin the course timeline text for each seed origin, the staff board states of a class composite and the slot name of a count layout, the refusals of the FHIR dictionary edit, a JSON-RPC id that is not a string, integer or null, a malformed or foreign section ID on the section move, a solution write that cannot make its directory, the "Fill a hole" refusal banners, and the blank-argument refusals of the suite section MCP tools. No behaviour changes.


## [0.6.73] - 2026-12-10

### Changed

- **Tests for APIServer mutation survivors (batch 15).** New tests pin the HTTPS redirect when the proxy header is not trusted, the pruning of expired login-attempt rows per key, the pending flag that an override carries for a student with no submission, and the grade of a result row that has only some grade columns set. No behaviour changes.


## [0.6.72] - 2026-12-10

### Changed

- **Tests from the fourteenth APIServer mutation batch.** Mutation runs on nineteen more APIServer files found survivors in the user-agent checks (`EditorBrowserEngine`, `SupportedBrowserMatrix`), the class composite spares and references, the dataset deals and the dashboard card series. New tests pin each iOS device token, each non-WebKit token, both halves of the Safari signature, the status and progress of a render that fails, the warnings for a job whose row is gone, which datasets an undealt student does not see, the bounded retry of a deal, the per-bucket student and assignment counts, the 30-day reach of the instructor cards, and a queue spike before the window opens.


## [0.6.71] - 2026-12-10

### Changed

- **CI flakiness: Family 12.** `docs/ci-flakiness.md` records a flake of `PersonalizationGradingParityTests`. A process stall made the evaluation subprocess of the worker claim time out, and the claim then sent the job with no personalized inputs and no log line. The entry gives the evidence and the product decision that is open.


## [0.6.70] - 2026-12-10

### Changed

- **Tests for seven more coverage gaps.** New tests pin the admin Deployment page's history rows, a release-notes paragraph outside a list, a blocked publish of shared dataset parts, the lab-schedule error texts, the composite settings labels for a count layout, the failure mask for a blank message, and the redirect URL of the new-assignment form. No behaviour changes.


## [0.6.69] - 2026-12-10

### Changed

- **Tests for the first mutation run on the manifest and setup-zip helpers.** A mutation run over `ManifestJSON.swift` and `TestSetupZipHelpers.swift`, which no earlier run had mutated, found places that no test read: the family id of the entry with a given name, the families and checks that no generated entry names, the Makefile check of a new runner setup, and each reason to fill a setup's shared directory alone. New tests in the existing suites now pin each one.


## [0.6.68] - 2026-12-10

### Changed

- **Tests for six gaps from the coverage report.** New tests pin the OIDC discovery-URL refusal of IPv6 unique-local and other loopback hosts, the BrightSpace grade selection when a total comes from the results or from nowhere, the course-achievement refusals for an empty assignment list and a single-assignment target, the `author_notebook_check` and `create_pattern_family` input refusals and section placement, and the result-text formatting of a JSON object with no message.


## [0.6.67] - 2026-12-10

### Fixed

- **The `contract-change` check no longer shows a cancelled run.** A pull request that was opened with labels ran the check once for each event, and all runs but one were cancelled. Now a label event runs the check only for the `minor-release` label.


## [0.6.66] - 2026-12-09

### Fixed

- **Groups tab lab rosters use the full width.** The groups table declared no
  column widths, so its fixed layout split the row into equal thirds and the
  roster was squeezed into the middle one, breaking usernames mid-word. The
  table now sizes its columns as the other list tables do, and the nested
  roster no longer inherits the row's break-anywhere wrapping. The MCP tab,
  Datasets, a dataset's "Attached to" list and the course Data page had the
  same missing column widths and are fixed too.

### Removed

- **Student numbers on the lab rosters.** The Groups tab no longer shows a
  student number column. No staff page shows one; a student sees their own
  on the Account page.


## [0.6.65] - 2026-12-09

### Changed

- **New tests for the notebook bytes cache, the script text cache, the zip notebook choice and the tab icon faces.** The sixteen mutation survivors that batch 13 left without an answer were each applied by hand. New assertions in the suites that already test these types kill the ones that a test can see, and the two that change only how often a cache does work are recorded as equivalent with their argument. No product code changed.


## [0.6.64] - 2026-12-09

### Changed

- **Tests for nine APIServer mutation survivors (batch 13).** A mutation run over six APIServer files found places that no test read: the underscore in a module name of the AST-structure notebook check, the `language_info` name that notebook normalization fills, the absent and unavailable results of `resolveNotebook`, the entry that `extractNotebookFromZip` picks, and the size half of the freshness checks in the notebook bytes cache. New tests in the existing suites now pin each one.


## [0.6.63] - 2026-12-09

### Changed

- **Tests for two APIServer mutation survivors (batch 12).** A mutation run over fourteen APIServer files found two places that no test read: the parameter list of the reference function in the differential test template, and the options of the failure-detail select in the notebook-check form. New tests in the existing suites now pin both.


## [0.6.62] - 2026-12-09

### Removed

- **Dead code after the stratified-sampling coverage work.** The catch-up sweep in `DatasetMaterializer.apportion` could not run after the budget cap from #3393; the largest-remainder pass always spends the whole budget. The unused setter on `AssignmentRequirement.requirementSpec` is gone too; the getter stays. No change in behaviour, schema or JSON shape.


## [0.6.61] - 2026-12-09

### Changed

- **New tests for the round-robin and union sorts, the zip entry cache, composite slot dealing, badge standings and a health-rule summary.** A mutation run on fifteen more APIServer files, and a hand application of the earlier run's sort phantoms, found survivors. New assertions in the suites that already test these types kill them, and two equivalent mutants are recorded with their argument. No product code changed.


## [0.6.60] - 2026-12-09

### Fixed

- **A flaky runner drain test.** `aStartedRunnerLogsItsConfigurationAndDrainsOnSigterm` sometimes exited with code 30 ("the runner did not drain") after the runner had drained. The task that sends SIGTERM ignored its own cancellation, so it ran out its loop at once and exited before the test finished its checks. It now stops when it is cancelled. Only the test changed.


## [0.6.59] - 2026-12-09

### Fixed

- **Single-shard mutation runs no longer cancel each other.** `mutation-weekly.yml` now keys its concurrency group on `only_shard`, so a dispatch for each lost shard runs on its own. Before, all runs shared one group, and GitHub cancelled the older of two pending runs. A full sweep still never runs twice at once.


## [0.6.58] - 2026-12-09

### Changed

- **The mutation sweep's test command runs about twice as fast.** `AvatarDrawWeightTests` drew the same 20,000 avatars again for each of about 40 shares; it now draws them once (26 s to 2 s alone). `RunnerProfileDetectorGapTests` ran a full capability detection in each of four tests; one detection now serves all four (16 s to 7 s alone). The assertions are unchanged. The sweep runs this command once per mutant.

### Changed

- **Editor smoke probes: kernel-boot report on a kernel-wait timeout.** When a probe in `Tools/editor-smoke-test/` waits for the kernel to reach idle and the wait expires, it now prints the `kernel_phase` and `kernel_error` events that the editor posted (`window.__ckKernelDiag`) and the console lines of the page, its frames and the kernel worker. The shared helper is `kernel-boot-diagnostics.mjs`. No timeout, retry or verdict changed. This collects the data that `docs/ci-flakiness.md` Family 11 needs, and the Family 11 entry now says where to read it.


## [0.6.57] - 2026-12-09

### Fixed

- **Stratified apportionment no longer gives a stratum more rows than it has.** `DatasetMaterializer.apportion` scaled each stratum past its size when the budget was larger than the file (a budget of 10 over strata of 2 and 2 gave 5 and 5). The callers already refused such a budget, so no student received the wrong rows. The budget is now capped at the file's row count.

### Changed

- **Tests for seven pure-logic gaps from the coverage report.** New tests pin the GitHub submit and course-bind failure sentences, kernel inventory loading, the lecture load-test report, the class-goal rows on the submission page, the apportionment cap, and the script-text cache for a zip whose central directory is larger than the end-record window.


## [0.6.56] - 2026-12-09

### Changed

- **CI flakiness: Family 11.** `docs/ci-flakiness.md` now describes a chromium editor smoke failure: the xeus-python kernel fetches all of its packages and never reports idle. It occurred on the scheduled `browser-probes` runs of 2026-12-04 and 2026-12-08, and a re-run passed. The cause is not known yet; the entry names the diagnostics to capture next.


## [0.6.55] - 2026-12-09

### Fixed

- **The slow mutation shards now finish.** The weekly mutation sweep lost three or four shards to the 180-minute job limit on 2026-12-02 and 2026-12-08. The mutate job now allows 300 minutes. The `--plan` estimate in `scripts/mutation-run.sh` now uses the costs measured on 2026-12-08 (run 48117989506): ~32 min fixed, ~65 s per mutant, one mutant per ~25 LOC.


## [0.6.54] - 2026-12-08

### Changed

- **New tests for alert deliveries, shebang scripts, round-robin matches and tournament seeding.** A mutation run on fourteen more APIServer files found survivors. New assertions in the suites that already test these types kill them. No product code changed.


## [0.6.53] - 2026-12-08

### Changed

- **New tests for byte sizes, identifier rules, the user context, lab goals and dataset checks.** A mutation run on twelve more APIServer files found survivors. New assertions in the suites that already test these types kill them. No product code changed.


## [0.6.52] - 2026-12-08

### Changed

- **New tests for runner and dataset paths that no test reached.** The coverage report showed branches in the runner, in RunnerCore and in the dataset estimates that no test ran. New tests check that a retry policy of zero attempts still runs the operation once, that a shebang with an unknown interpreter passes the decision to the content check, and that a script name with no extension stays whole as the test name. Tests check that a notebook whose cells are not objects is refused, that a student notebook that cannot be read is refused with its file name, and that a helper notebook that cannot be read is skipped. A test checks that a failed scratch copy of a test setup throws, leaves nothing behind and keeps the cache entry. Tests check that a partition that does not split the file gives total overlap, that one preflight seed makes the median equal to the worst value, and that a FHIR coding with no usable code is not listed. No product code changed.


## [0.6.51] - 2026-12-08

### Changed

- **New tests for LTI launch refusals, attached content items and group-name refusals.** The coverage report showed refusals that no test reached. New tests check that an LTI login that matches two registrations without a client ID is refused, that a launch with no state or token is refused, that a launch is refused when its platform was disabled after the login, and that a trusted username that names an admin account is refused at the launch, with the sentence that the error page shows. A test checks that the login passes the platform's message hint back. A test checks that an LTI account that lost its link is used again, not made twice. A test checks that a content item attached to an assignment cannot move to another section on its own. Tests check that a group name over the limit is refused and that each group-file refusal says what to fix. No product code changed.


## [0.6.50] - 2026-12-08

### Changed

- **Swift package pins are current.** Seven root-package pins move to their newest releases: multipart-kit 4.7.2, swift-asn1 1.7.6, swift-collections 1.7.7, swift-configuration 1.6.0, swift-distributed-tracing 1.8.0, swift-nio 2.105.3 and swift-nio-extras 1.35.4. The `wasm/` JavaScriptKit bump is a separate pull request.


## [0.6.49] - 2026-12-07

### Removed

- **The "Course data" link on the course dashboard.** Notebook students already have each dataset in the editor, so the link was noise. The Data page stays at its URL, and the upload page still links to it.

### Changed

- **New tests for the Schedule of Classes refusals and the student board choice.** The coverage report showed four refusals in `UWScheduleParser` that no test reached: a table with no Class column, a class row before its headings, a class row with no component and section, and a second time line that is not a valid date range. New tests check each one. A test also checks that a stored date that is not an ISO date shows as stored. A last test checks that, on a per-group leaderboard, a student with no session attendance sees the group they ranked in before their own group. No product code changed.

### Changed

- **New tests for two error paths of the lab-times read.** The coverage report showed two branches of `LabScheduleService.read` that no test reached. One test checks that a course code with no catalog number (for example "LEARN-SANDBOX") is refused before any page is fetched. The other checks that a fetch error of another type is reported as a failed fetch. No product code changed.

### Changed

- **Docs drift from the 2026-12 docs audit.** The manifest v2 note now says that it is implemented, the MCP roadmap no longer gives a tool count that drifts, and the release-gate note says in the past tense that the gate shipped before 0.6.0.

### Changed

- **New tests for three identifier and file rules.** A mutation run on more APIServer helpers found six survivors, and new tests now kill all six. The tests check that a C++ name starts with a letter or an underscore, that Racket refuses `+inf.0`, `-inf.0`, `+nan.0` and `-nan.0` as names, and that a dataset write to an empty path makes a real file. No product code changed.

### Changed

- **New tests for six APIServer helpers.** A mutation run on more APIServer helpers found 24 survivors, and new tests now kill all of them. The tests check the Java identifier rule and the generated Java class name at each end of each character range, the runner-requirement fields of the assignment form, JSON arrays as Jupyter JSON content, lab meeting rows that differ in time or days, and an output section that another section follows. No product code changed.

### Changed

- **New tests for six more APIServer helpers.** A mutation run on more APIServer helpers found 20 survivors, and new tests now kill 18 of them. The tests check the names of unsaved-draft backups and which backup the page links, a pending deploy-mode request, the draft suite rows (both notebooks hidden, tests marked, rows sorted by order and then name), the dataset delivery notes, the drift chip's worst column, the diagnostics read from a setup zip, and the raw-script overlay on a zipped script. The other two survivors sit behind a database write, which these tests do not reach. No product code changed.

### Changed

- **New tests for four more APIServer helpers.** A mutation run, this time with a database, on seven more APIServer helpers found 15 survivors. New tests kill 13 of them, and one existing test kills one more. The tests check the fallback search for a validation solution, the two fields that each mean an assignment has a solution, the public ID format, a second assignment that gets its own ID and slug, the natural order of the runner table, the order of suite entries with and without a config, and an unknown shebang. The last survivor needs a random public ID to collide, which no test can cause. No product code changed.

### Changed

- **New tests for four more APIServer helpers.** A mutation run on eight more APIServer helpers found four survivors. New tests kill all four. The tests check that only a staff extension with no slip-day spend ends the claim window, the "failed tiles" label on the class-composite edit page, the fix text for a whole-file sample, and the dataset parts that a sweep keeps. No product code changed.

### Changed

- **Mutation run on 18 more APIServer service files (batch 7).** Two new tests kill the three real survivors: the singular and plural word (two mutants) in the `courseKeyShadowed` alert summary, and the size cap below which the activity-event throttle evicts no entry. No product code changes.

### Changed

- **A new test for the wardrobe grant cache.** A mutation run on eleven more APIServer helpers found one survivor. A new test kills it: below its capacity, the cache of complete wardrobe grants keeps every entry. No product code changed.

### Fixed

- **A test now pins the retention period of a superseded dataset part.** A mutation run found that no test failed when the dataset part sweep removed a superseded fingerprint directory before its 24-hour retention ended. `DatasetPartStoreTests` now sweeps one minute before retention ends and checks that the directory and its mark are still there.

### Changed

- **The mutation triage procedure reads single-shard re-runs.** A `mutation-weekly.yml` run dispatched with `only_shard` files no issue, so its survivors had no reader. Step 1 of `Tools/maintenance/mutation-survivors.md` now tells the steward to download the report of each such run after the sweep and triage its survivors.

### Changed

- **A test for the end of script output capture, from the shard 9 re-run of the 2026-12-01 mutation sweep.** The sweep found that `ScriptCapture` could signal completion at the first stream's EOF in place of the last, and no test failed; the later stream's output would then be cut short. `ScriptCaptureStreamTests` now runs a script whose background child writes to stderr two seconds after stdout closes and the main process exits, and checks that the line arrives. No product code changes.

### Fixed

- **A timed-out mutant no longer leaves test processes running.** SwiftPM starts `swift-test` and `swiftpm-testing-helper` each in a new process group, so the mutation wrapper's group signal reached only the `swift` driver. `Tools/mutation/run-in-group.py` now records every descendant of the command by process tree and stops those too. Concurrent `scripts/mutation-run.sh` runs also no longer share one warning-probe directory.

### Fixed

- **A mutation run no longer removes a `guard let`.** The patched Muter removed a whole `guard let` statement as a side effect. The next use of the bound name then did not compile, and the run could not mutate the file at all. `Tools/mutation/0003-keep-named-bindings.patch` now keeps a `guard` statement that has an optional binding or a pattern in its conditions, as it already kept a named `let`.

### Security

- **minimatch 11.0.10 in the frontend lint tooling.** The root lockfile moves minimatch from 11.0.9 to 11.0.10, inside the existing override range, to close a low-severity advisory on the shared matcher cache. It is a dev dependency of ESLint only; nothing that the server serves changes.

### Changed

- **The dead-code scan skips accepted results.** `.periphery.yml` reads a checked-in baseline of the results that the weekly review keeps on purpose (Fluent properties, `CodingKeys`, required parameters). The weekly report now shows only new results. Each scan also writes a fresh `baseline.json` in its artifact.

### Changed

- **The student dashboard statement budget is 19.** #3370 removed the Course data link and the query behind it, so the page sends one statement less. The budget now catches a return of that statement.


## [0.6.48] - 2026-12-04

### Added

- **Lab meeting times on the Groups tab.** "Fetch lab times" reads each lab's days and times from UW's public Schedule of Classes, matched by section ("Lab 103" is LAB 103), and a daily refresh reads them again for LEARN-synced labs. The Groups tab, the lab rosters and the student's lab chip on a per-group board show them. No room is read or stored. A failed read keeps the stored times and says why (docs/lab-groups.md, "Lab times").


## [0.6.47] - 2026-12-03

### Added

- **Pending students' LEARN labs.** The LEARN group sync now records the lab of each student who has not signed in yet, without making them a member. The Groups tab counts each lab as enrolled and pending students, the Students tab shows a pending row's lab, and a student's first sign-in places them in that lab.
- **Lab rosters on the Groups tab.** Each group's count opens the list of its students: enrolled members with username and student number, then pending students, marked.


## [0.6.46] - 2026-12-03

### Fixed

- **The graded-toast browser probe no longer reads an empty caption.** The toast fills its text one frame after it shows. The probe now waits for the caption before it reads the toast. The scheduled `browser-probes` run of 2026-12-02 failed on this race.


## [0.6.45] - 2026-12-02

### Added

- **Import students from LEARN.** A course linked to a LEARN org unit has an "Import students" button on the LEARN tab (and a link to it in the Students tab's Add menu). It enrols the classlist members whose LEARN role is Student through the same pre-enrolment path as the CSV enrolment, so a student who has not signed in yet is enrolled at first sign-in. It only adds: staff on the classlist, hidden roles such as the API service account, and existing enrolments are left as they are. An empty or student-less classlist imports nothing. See `docs/brightspace-setup.md`.
- **A new student gets their LEARN lab group at first sign-in.** When a pre-enrolment becomes an enrolment at sign-in, the course's LEARN group sync runs once in the background, so the student no longer waits up to ten minutes for the sweep. It is best-effort (a LEARN failure is logged and never affects the sign-in) and gated to one run per course every 45 seconds. See `docs/lab-groups.md`, "The LEARN sync".


## [0.6.44] - 2026-12-02

### Changed

- **Content-item route tests.** Tests now pin the add-lecture-notebook form, the cleanup after a failed attachment write on create, and a content reorder by an admin with no active course.


## [0.6.43] - 2026-12-02

### Changed

- **Tests: a course bundle import refuses more malformed bundles, and takes an older bundle's starter notebook from its zip.** The import suites now prove that an unknown dataset format, a non-CSV dataset in a version 2 bundle, a missing submission file and a bad content attachment name each stop the import before it creates the course.


## [0.6.42] - 2026-12-02

### Changed

- **LEARN page presenter tests.** Tests now pin the no-active-course state, a deleted active course, and the newest sync attempt shown on each grade-item row.


## [0.6.41] - 2026-12-02

### Changed

- **Tests for the editor drive's write refusals.** New tests pin the save-body decode errors, a directory save, the rename refusals, the untitled-folder limit, a save at the top of a user folder, and the lecture-notebook write gate for students.


## [0.6.40] - 2026-12-02

### Changed

- **Tests for the working-copy fallbacks.** New tests pin what the notebook working-copy store does when a course seed cannot be read, and while a shared dataset source is missing.


## [0.6.39] - 2026-12-02

### Changed

- **Health alert tests.** Tests now pin the pending-queue age, a rule whose query fails, the details of a version-skew page, a nil webhook URL, and the sweep loop that starts at boot.

### Changed

- **Tests: the runner claim route handles a failed read while it builds the job.** `WorkerRoutesTests` now proves that a failed assignment seed read still hands out the job, and that a failed course seed read, a failed deal number read, or a forwarded host that is no URL authority fails the payload with 500 and leaves the claim for the stale-claim sweep.


## [0.6.38] - 2026-12-02

### Changed

- **Tests pin how a match claim fails.** The opponent-selection suite now covers a hill with an unbuildable download link and a database error at each step that opens a match row.


## [0.6.37] - 2026-12-02

### Changed

- **Lecture notebook service tests.** New tests pin the language change, the setup copy, the blank-notebook refusal and the cleanup after a failed create.


## [0.6.36] - 2026-12-02

### Changed

- **Tests pin the lecture-notebook update path.** `update_content_item` changes a lecture language, and refuses an empty `lectureNotebook` or an unknown or editorless language before any write.

### Changed

- **Tests for the LTI record reaper monitor and pre-enrollment failures.** New tests pin the monitor sweep, and the three failure paths that resolve pending pre-enrollments at login.

### Changed

- **The support-file URL fetcher has tests for its client limits.** New tests pin that the fetch follows no redirect and has a connect and a read timeout.


## [0.6.35] - 2026-12-02

### Fixed

- **A timed-out mutant no longer stops a mutation shard.** Muter starts `Tools/mutation/run-in-group.py` with SIGINT blocked, so the wrapper did not see Muter's timeout and the mutant ran on until the job limit. The 2026-12-02 sweep lost shards 5, 8 and 9 this way. The wrapper now unblocks its stop signals before it starts the test command.


## [0.6.34] - 2026-12-01

### Fixed

- **Linking a course works with UW's LEARN API role.** The `sphs-dev` role may read classlists but not the org structure, so confirming an org unit answered 403 in every course, enrolled or not. On that 403 Chickadee now confirms the course through the service account's own enrollment in it, which also gives the course name.


## [0.6.33] - 2026-12-01

### Changed

- **LEARN lab groups show as "Lab 101".** The LEARN group sync shortens Quest's class-section names (`1271-HLTH.230.101.1.LAB`) to the component and section number, so boards, the present page and the Groups tab show "Lab 101". A name whose short form would clash with another lab's, such as a cross-listed pair, keeps LEARN's name.


## [0.6.32] - 2026-12-01

### Added

- **The Groups tab reads lab groups from a LEARN group category.** "Read from LEARN" now opens a picker that lists the course's LEARN Sections and each of its group categories, read from LEARN only when asked. Choosing a category (UW's labs arrive as a Quest category, one group per lab) reads its groups at once and keeps them in sync every ten minutes. A synced set has "Change source".


## [0.6.31] - 2026-12-01

### Fixed

- **A local mutation run no longer leaves test processes behind.** Muter stopped a timed-out mutant by interrupting the `swift` driver, and the `swift-test` it had started kept running with no parent. `scripts/mutation-run.sh` now runs each mutant through `Tools/mutation/run-in-group.py`, which stops the whole process group, and stops anything left in the mutated copy when it exits. The nightly steward also stops stray test processes from mutation copies and subagent worktrees, and reports the others.


## [0.6.30] - 2026-12-01

### Fixed

- **Change org unit works for a course that pushes as the service account.** The LEARN tab offered the control on a deployment with a LEARN service account, but saving refused with "Connect your LEARN account first". An instructor with no LEARN key of their own can now link the course. The course keeps its sync identity, and on this path the link is saved only when the service account's key confirms the org unit in LEARN; an org unit it cannot see is refused and nothing changes.


## [0.6.29] - 2026-12-01

### Fixed

- **The nightly steward no longer stops at once on some nights.** Its procedure told it to load the `steward` skill, and a built-in Claude Code skill with the same name, which starts only from a typed command, answered instead. The run then ended after a few seconds (2026-11-26 and 2026-11-30). The procedure now reads `.claude/skills/steward/SKILL.md` by path and says not to call `/steward`.


## [0.6.28] - 2026-12-01

### Changed

- **The weekly performance procedure matches the steward rules.** Fix branches start with `steward/`, so a fix may extend an existing test suite. A merge uses `gh pr merge N --auto --squash`, the form the unattended run may use. While a minor release is pending, a merged fix reaches only the dev server, and the run records that instead of waiting 45 minutes for a production deploy.

### Changed

- **The instructor submissions roster is 7% lighter.** Each row's action forms no longer post a hidden `returnTo` field. Every row action already returns to the roster when none is given. On the 300-student benchmark the page falls from 974,648 to 905,348 bytes.


## [0.6.27] - 2026-12-01

### Changed

- **Tests: `get_support_files` refuses to read a binary support file.** `GetSupportFilesToolTests` now puts a binary `logo.png` in the setup zip. The tool lists the file, and refuses to read it as not UTF-8 text instead of returning garbled content.

### Changed

- **Tests: `update_suite` moves a script into a suite section and out again.** `UpdateSuiteToolTests` now sets a script's `sectionID` to a section and then clears another script's section with an empty `sectionID`, and reads the saved manifest after each edit.


## [0.6.26] - 2026-12-01

### Changed

- **Tests: `create_dataset` refuses a promote with no filename, or with a filename that is not a dataset format.** `CourseDatasetToolsTests` now promotes a support file with no `filename`, and promotes `notes.txt` with `format: "csv"`. The tool refuses each with the fix in the message, and the library gets no dataset.


## [0.6.25] - 2026-12-01

### Changed

- **Tests: `delete_support_file` refuses a file that a pattern family generates.** `DeleteSupportFileToolTests` now asks the tool to delete a generated test. The tool refuses with a pointer to `delete_suite_item(familyID:)`, and the file stays in the setup zip.


## [0.6.24] - 2026-12-01

### Removed

- **Unused slug-allocator parameter.** `uniqueAssignmentSlug` no longer takes
  `excludingAssignmentID`. No caller sent it, so the filter behind it never ran.


## [0.6.23] - 2026-12-01

### Changed

- **Tests: `create_pattern_family` refuses a parallel array of the wrong length.** `CreatePatternFamilyToolTests` now sends a case whose `argsProvided` or `argVarRefs` has a different length from its `args`. The tool refuses it with the field named, and saves nothing.


## [0.6.22] - 2026-12-01

### Changed

- **Tests: the suite editor refuses a malformed item.** `SuiteRouteTests` now sends `PUT /suite` with a `family` row that has no family, a `check` row that has no check, and a row of an unknown kind. Each save is refused with 400 and its reason, and the suite stays as it was.


## [0.6.21] - 2026-12-01

### Changed

- **Tests: staff land on their own lab's leaderboard.** `LeaderboardPerGroupTests` now opens a per-group leaderboard as a TA who is a member of Lab 102, once with no `?group=` and once with a group outside the set. Both times the page shows Lab 102's board, not the set's first group.

### Changed

- **Tests: `get_assignment_version` refuses a file it cannot read.** `AssignmentVersionToolsTests` now asks for a binary file of a past version, which the tool refuses as not UTF-8 text, and for a file whose stored blob is gone, which the tool reports as missing from the blob store instead of as an empty file.


## [0.6.20] - 2026-12-01

### Changed

- **Swift package pins.** Bumped swift-configuration 1.5.0 to 1.5.1,
  swift-crypto 5.1.2 to 5.2.0, swift-nio 2.105.1 to 2.105.2 and swift-nio-ssl
  2.37.7 to 2.37.8 (#3306).


## [0.6.19] - 2026-12-01

### Fixed

- **The weekly ZAP baseline scan has time to build the server.** The cold Docker build now takes about 29 minutes, and the job limit of 30 minutes cancelled the 2026-11-30 run before the scan started. The limit is now 50 minutes.


## [0.6.18] - 2026-11-26

### Changed

- **Test the FHIR version notice and the incomplete dictionary form on the Datasets tab.** `InstructorDatasetsTabTests` now adds a new version of a FHIR dataset through the web route and checks that the notice says the descriptions carried over. A second test checks that a CSV version does not show that sentence. A third test checks that a dictionary form with arrays of different lengths is refused and changes no prose.


## [0.6.17] - 2026-11-26

### Changed

- **Test the grade override on the student dashboard.** `WebRoutesIndexTests` now gives a student an instructor grade override and checks that the dashboard row shows the override in place of the runner grade, marks the grade as overridden, and ignores an override for another student on the same assignment.


## [0.6.16] - 2026-11-26

### Changed

- **Test the dropped-column notice on a new dataset version.** A test now uploads a new version of a course dataset without one of its columns on the instructor Datasets tab, and checks that the notice names the missing column.


## [0.6.15] - 2026-11-26

### Changed

- **Test the lecture notebook link in course bundle import.** `CourseBundleRoundTripTests` now exports a course with a lecture notebook, imports it, and checks that the imported item points at the imported setup and not at the source setup. A second test checks that an item whose lecture setup is not in the bundle imports as an ordinary item.


## [0.6.14] - 2026-11-26

### Changed

- **Tests for the slip-days panel refusals and messages.** New tests check that a budget adjustment past the per-student limit is refused and not saved, that a refund of an unknown spend is refused, and that each result message of the instructor Slip days tab shows on the page.


## [0.6.13] - 2026-11-26

### Changed

- **Test the material attachment on course bundle import.** A new round-trip test checks that a content item attached to an assignment is attached to the imported copy of that assignment, and that a standalone item stays standalone.

### Changed

- **Test that the staff Recompute counts assignment badges.** `CourseAchievementsTests` now calls the roster evaluator that the staff Recompute uses, for a course achievement that needs one assignment badge. It checks that the evaluator grants nothing before the student has the badge and grants the course achievement after.


## [0.6.12] - 2026-11-26

### Changed

- **Test the live-session window refusals.** A new test in `ActivityEditPageTests` posts the instructor window form with a time the server cannot read, and with a window that closes before it opens. It checks that each gets an error and that the stored window stays the same.


## [0.6.11] - 2026-11-26

### Changed

- **Test the validation verdict on the assignment.** `ValidationVariantTests` now posts a primary validation result through the worker result route and checks that the assignment's `validationStatus` changes from `pending` to `passed` for an all-pass run, and to `failed` for a failed, errored or timed-out test, a failed build and a run with no tests.


## [0.6.10] - 2026-11-26

### Changed

- **Test the grading adjustments in the personal-data export.** `DataExportRoutesTests` now checks that an export carries the student's grade overrides (assignment title, percent, note, time granted) and spent secret-reveal tokens (assignment title, time spent). An override for a setup that no assignment uses exports no title. No product code changed.


## [0.6.9] - 2026-11-26

### Changed

- **Tests: a worker report on a contribution assignment schedules the class corpus run.** `ClassCorpusTests` now posts a student's result through the real worker result route and checks that the class corpus run starts, and that an ordinary assignment starts none. The worker result-report helpers moved from `WorkerRoutesTests` to the shared `WorkerClaimTestFixture.swift`.


## [0.6.8] - 2026-11-25

### Added

- **Lecture notebooks.** A course can host an ungraded lecture notebook that students open and run in the notebook editor, each in a copy of their own. It has no Submit button, no grade, no LMS push and no validation. Staff add one from a section's "+ Add" menu (title, language, optional `.ipynb`) and edit it in the editor with "Save lecture notebook". MCP agents author one with `create_content_item` / `update_content_item` (`lectureNotebook`) and read it with `get_lecture_notebook`. See `docs/lecture-notebooks.md`.


## [0.6.7] - 2026-11-25

### Security

- **LTI audit follow-ups before the W27 production registration.** Every call to an LTI platform (key set, token, grades, roster) now has a 20-second deadline and a 4 MiB body cap. A launch token older than the login window, or with a future `nbf`, is refused, and tests show that `alg: none` and HS256 tokens are refused. `POST /lti/deep-link/bind` no longer creates the tool key on a deployment with no platform. The audit log now records the "Trust username" switch on every platform change, and each enrollment a launch creates (`lti.enrolled`). Fixes L-4, L-6, L-7 and L-8 of `docs/compliance/lti-audit-2026-10.md`.


## [0.6.6] - 2026-11-25

### Removed

- **Dead code from the 2026-11-22 dead-code scan.** Two lab-group model initializers that nothing called, and two parameters that their functions never read: `app:` on `materializeValidationGrading` and `courseUUID:` on the BrightSpace `syncSummary`. Also 14 unused test helpers, properties and parameters. Behaviour does not change.


## [0.6.5] - 2026-11-25

### Added

- **REST API reference.** `docs/rest-api.md` documents the HTTP interfaces for programs: the four kinds of authentication (session with CSRF, the runner's HMAC signature, bearer tokens, third-party signatures), the runner protocol, the `/api/v1` submission, browser-grading and test setup endpoints, the JupyterLite contents API, and the GitHub, LTI, SSO, OAuth and MCP endpoints, with their bodies and status codes. `Sources/APIServer/CLAUDE.md` now points to it and no longer lists runner paths without their `/api/v1` prefix or a `PUT /instructor/:id/families` endpoint that the unified suite endpoint replaced.


## [0.6.4] - 2026-11-25

### Added

- **CONTRIBUTING.md and a Sponsor button.** CONTRIBUTING.md sets out how a change gets in (an issue first for large changes, then a pull request that the maintainer reviews), the local checks to run, the rules the code follows, and the licence of contributions. `.github/FUNDING.yml` adds the repository's Sponsor button, which links to GitHub Sponsors.

### Changed

- **Coverage floor raised from 80.0 % to 94.0 %.** Line coverage has held at 96.6 % on main, so the old floor left about 15,000 lines of slack. The nightly coverage run now fails below 94.0 %. The README also shows the measured coverage from Codecov next to the floor.


## [0.6.3] - 2026-11-25

### Changed

- **`DatasetMaterializer.apportion` no longer takes a `total` argument.** The function did not read it. The stratified split is the same for every input.


## [0.6.2] - 2026-11-25

### Added

- **README badges.** CI status, the coverage floor, the latest release, Swift, platforms and license join the OpenSSF Scorecard badge. Every badge but two reads its value live; the coverage floor is read from `test-coverage.yml` on main, so raising the floor raises the badge. The Swift badge is static, so `scripts/check-readme-badges.sh` (a `format-lint` step, with a guard fixture) holds it to `swift-tools-version`.


## [0.6.1] - 2026-11-25

### Security

- **Signed releases and more pinned dependencies (OpenSSF Scorecard).** Every GitHub Release, pre-releases included, now carries a source tarball of its tag and a Sigstore-signed provenance file (`.intoto.jsonl`) made by `actions/attest-build-provenance`; `gh attestation verify chickadee-<version>.tar.gz --repo JimWallace/Chickadee` checks a download. The CI test image builds from the mirrored Swift base by digest, not by tag. The Dependabot extension rebuild installs JupyterLab from a hash-locked file, which it recompiles when the npm pin moves. The deployer and the snapshot, restore and deploy scripts read a JSON response into a variable before parsing it, instead of piping `curl` into `python3`, which Scorecard reads as running downloaded code.


## [0.6.0] - 2026-11-25

### Removed

- **The unused `course_sections.default_grading_mode` and `default_assignment_type` columns are dropped.** A section has carried no grading mode or type since assignment types phase 3, and no model maps either column in v0.5.988 or later, so the old color of a blue-green deploy is unaffected. A rollback to an older release whose model maps `default_grading_mode` needs the migration reverted first, which restores both columns. A course bundle still writes `defaultGradingMode: "worker"` for older importers.

### Removed

- **The legacy `patternFamilies` / `notebookChecks` manifest keys are no longer written.** The v1 form of a manifest (what the MCP manifest resource, MCP `get_assignment_version` and course-bundle export send out) now carries only `testItems`, which every supported reader has read since 0.4.206. Old manifests and bundles that carry only the legacy arrays still decode: the read-side migration stays. The runner job and the browser runner never carried these keys.
- **One retest per assignment with pattern families or notebook checks.** `manifestHash` hashes the v1 form, so the hash of every such assignment changes. Its next edit after the upgrade, even a cosmetic one, retests its student submissions once (`lastRetestedManifestHash`), adds one version-history row, and until then MCP `list_assignment_versions` shows no version as current. Assignments without families or checks are unaffected.

### Changed

- **Chickadee 0.6.0.** Closes the 0.5 series and opens the multi-course pilot, in which several courses run live class activities at once. The system this milestone snapshots: seven assignment languages (Python, R, Lua and Octave in the browser on xeus kernels; C++, Racket and Java upload-only), each declared by its assignment; browser and native grading sharing one RunnerCore; the assignment workbench, per-student datasets and the course dataset library; class activities from leaderboards to tournaments, class goals, lab groups and course achievements; class handles and avatars; LTI 1.3 and GitHub submissions; and production deploys gated by mode, with contract changes shipping only in a minor (`docs/release-gate.md`). The 0.5 release history is archived in `CHANGELOG-0.5.md`, headed by a one-line-per-theme summary of the series. Three changes are incompatible, each with its own entry in this release; read them before approving the deploy: the runner's `--worker-secret` flag is removed (#2226); the manifest no longer writes the legacy arrays, so an assignment with families or checks is retested once, on its next edit; and the runner sandboxes by default (#2348), so one that passes no flag, on a host that cannot sandbox, does not start.

### Removed

- **The runner's `--worker-secret` flag no longer does anything** (#2226), deprecated since #2220. It put the runner secret in the runner's command line, where every test script can read it from `/proc`, also inside the sandbox, and so sign worker API calls such as reporting its own result. The runner now takes the secret only from `RUNNER_SHARED_SECRET` or the `.worker-secret` file. A runner still started with the flag boots as before and prints a warning; remove the flag from its start command, because its value stays readable by test scripts while it is there. The server's own `--worker-secret` flag is unchanged.

### Changed

- **The runner sandboxes test scripts by default** (#2348). Before, it ran them unsandboxed unless started with `--sandbox`. A runner that already passes `--sandbox` behaves exactly as before: the flag is still accepted and changes nothing. `--no-sandbox` turns the sandbox off, and with both flags the last one wins. A runner on a host that cannot start the sandbox (no unprivileged user namespaces, or Docker's default seccomp and AppArmor profiles) now refuses to start and says why, where before it graded unsandboxed. This includes a bare-metal runner from `deploy/chickadee-runner.service` and `swift run chickadee-runner` in development, which passed no flag. Allow the namespaces, or add `--no-sandbox` to that runner's start command.

### Fixed

- **The admin course page lists assignments that share a due date in a fixed order.** The list sorted only by due date, so the order of a tie depended on which index the database planner chose. When `DropCoveredIndexes` removed `idx_assignments_course_id`, the tie flipped and the `admin-course` visual baseline failed on `main`. Ties now go oldest first (creation time, then id).

### Fixed

- **Database card: review fixes.** A configuration change whose audit entry cannot be written now fails and rolls back visibly, instead of committing nothing in silence. The collation is read from `datlocale` when the database uses the ICU or builtin locale provider (PostgreSQL 17 and later), and the card shows the provider beside it. The stored configuration tolerates a field added or removed by another version of the server, and the compare-and-set update matches the stored value exactly as read, so a server never retries the same change every minute. The MCP pool reads "Shared", "Separate role" or "Same role", and the "Previously" note names at most three changes.
- **The first reading is the baseline.** The card's first reading becomes its baseline. So the PostgreSQL 16 to 18 upgrade that ships in the same release is recorded in the deploy history ("db-upgrade ok 16->18"), but not as a "Database configuration changed" audit entry. Later changes are recorded.

### Added

- **Database card on the admin Overview.** The Overview shows the live database configuration: the PostgreSQL version, data checksums, size, `max_connections`, whether `pg_stat_statements` is loaded, encoding, collation, and whether the MCP pool connects as its own role. A read that fails shows "unavailable" and the page still renders. The server records the configuration at boot and when the Overview refreshes it (at most once a minute), so the card says since when it holds and what it was before; a change writes one "Database configuration changed" audit entry, even when two servers start together. The admin MCP tool `get_deployment_info` reports the same reading under `database`. No credential, host or role name is shown.

### Changed

- **APITests layout matches its folders.** Misplaced suites moved to their feature folders, multi-suite files split one suite per file, `Diagnostics/` dissolved, single-folder helpers moved next to their users and the page fixtures into `PageFixtures/`; `APITestsLayoutTests` now checks the folder set against `docs/testing-conventions.md`.

### Fixed

- **The image build no longer fails when Docker Hub serves a layer from S3.** The egress allowlist of the `docker-build.yml` push job did not include the Docker Hub S3 blob host. On 2026-11-21, 6 runs failed at "Set up Docker Buildx", 3 of them release-tag builds that published no image. The host is now on the list.

### Changed

- **CI mirrors `postgres:18` into GHCR.** First step of the Postgres 16 → 18 upgrade (#3148): the image must be in GHCR before the test jobs can point at it.

### Changed

- **Core symbols that no other module uses are now internal (#3234).** `AvatarCrestShape`, `DatasetSeedDerivation`, `JSONReindenter`, `ZipArchiverError`, `listZipContents(zipPath:)` and `runZipProcessExpectingSuccess` lose their `public` keyword. The tests that use them now import Core with `@testable`. Behaviour does not change.

### Changed

- **CoreTests grouped by subject.** The 167 flat files in `Tests/CoreTests` now sit in twelve subject folders, `CoreCodableTests` is split into one suite per type it covered, and `StreamedDigestTests` has its own file; no test or assertion changed.

### Changed

- **Tests for the success path of the admin `get_query_stats` tool.** The scripted catalog database and the stats-schema fixture moved from the `QueryStatistics` tests into a shared test file. A new `useScriptedCatalog` helper makes the scripted database the one that a request reads, so the tool's ready path (totals, order, limit, share of total, reset date, hidden-text note) and its two unavailable states now run on every test database.

### Changed

- **Tests for the student submit, slip-day and solution routes.** New tests cover the upload form redirect and file-type refusal, an unknown test setup on the browser JSON doors, the runner-submit filename rule, the stacked slip-day confirmation page and the solution link on the result page.

### Fixed

- **Deleting an assignment or a course removes its activity rows.** Badges, leaderboards, king-of-the-hill matches and champions, round-robin standings, tournaments and the LTI push queue, for the class and each lab group, kept a student's ID and submission after the delete. `assignments.slug` is now NOT NULL, as the model already assumed.

### Changed

- **Database design rules and guards.** `docs/database-design.md` states the rules for a new table, migration and query. New guards read the migrated catalog: no index is covered by another, no non-optional model field sits over a nullable column, and a delete leaves no row keyed to what it deleted. A claim and a result report get statement budgets beside the page budgets. Four covered indexes were dropped, and a `db-review` agent covers the judgment half.

### Fixed

- **One running tournament, one BrightSpace credential, one validation batch and one lab group set per scope, held by the database.** Each was a read-then-write that two requests at once could both pass. A migration removes any duplicates first, keeping the newest row.

### Changed

- **Fewer statements on grade pushes, coverage and the claim path.** Class coverage, grade-override flags, the LTI queue and BrightSpace requeue write in one statement instead of one per row; grade overrides set and clear in one transaction. The classmate chooser, the queue-depth timeline, the activity chart, the data export's audit filter, the metrics series and the class-goal sweep do their picking and counting in SQL. The connection-budget comments now count both servers of a blue-green deploy.
- **The class-goal sweep skips archived courses.** Their goals are history; a course archived before a goal's deadline keeps the snapshot it had, with no freeze and no new grade push.

### Fixed

- **`scripts/db-major-upgrade.sh` works end to end on PostgreSQL 16 → 18.** Its inventory query failed on every run (`text || "char"` is ambiguous), the PostgreSQL 17 `MAINTAIN` privilege made the before/after inventory differ, and a failed run hung forever after its rollback instead of exiting; the CI test (#3148) now passes in about a minute and also covers `--pin-current`.

### Added

- **`scripts/db-major-upgrade.sh` moves the Compose `db` to a new PostgreSQL major version.** It dumps the roles and the database, restores them into a new volume on the new version, compares a full inventory of the two (row counts, migrations, roles, grants, RLS policies, columns, indexes, sequences, database settings), and rolls back to the untouched old volume on any failure. `--check` runs the preflight only, `--recover` repairs an interrupted run, and `--pin-current` pins the running version. The live image and volume are recorded in `docker-compose.db.yml`, which every deploy script now includes. A new workflow runs the script end to end, 16 to 18, against real images (#3148).

### Changed

- **PostgreSQL 18 is the default.** Fresh installs get `postgres:18` (with `PGDATA` kept at `/var/lib/postgresql/data`), and CI tests against 18. An existing host keeps its version until `scripts/db-major-upgrade.sh` moves it; see "PostgreSQL major upgrade" in `deploy/README.md`.
- **`scripts/restore.sh` restarts the runner with `--no-deps`,** so a restore can no longer recreate `db` as a side effect.

### Fixed

- **The PostgreSQL major upgrade no longer rolls back on an owner-default grant.** The verify step compared the raw ACL of each table, schema and database. A table with explicit grants equal to the owner defaults restores with no explicit grants, so the check reported a difference and rolled back. It now compares effective privileges. A lost or extra grant still fails the run.

### Removed

- **The `isOpen` convenience initializer of `APIAssignment`.** Only tests called it. The tests now give `visibility:` to the remaining initializer (`.open` for `true`, `.closed` for `false`). Refs #3234.

### Removed

- **Five functions that only tests called.** The 2026-11-21 audit of code that only tests use removed `WorkerActivityStore.knownRunnerVersions`, `loadClassGoalViews`, `MetricsCardWindow.label(forBucketStart:)`, `ReflectionCells.hasTaggedCells` and the `DatasetResolver.resolve` overload with a course seed and no deal number. The tests now call the production functions. No behaviour changes.

### Removed

- **Seven overloads that only tests called.** The `testSetupID:` forms of `recordActivityMatch`, `awardClassBadgesFor100Percent`, `recordClassItemCoverage` and `recordLeaderboardEntry`, `LTIGradeSyncQueue.queue(submissionID:testSetupID:on:)`, `CompositeSlots.slot(assignmentID:...)` and the section-less `AuthoredSuiteItem.family(id:)` are gone. The tests now call the forms that production uses (#3234).

### Removed

- **Two overloads that only tests called.** `ScriptRunner.run(script:workDir:timeLimitSeconds:)`, the form with no `env:`, and `AvatarStore.ensureHandle(for:on:)` for an enrollment are gone. The tests now call the production forms (`env: [:]`, and the user form). Behaviour does not change (#3234).

### Removed

- **Three dataset overloads that only tests called.** The forms without a course seed or a deal number of `PersonalizationSubstitution.resolve`, `DatasetResolver.resolve` and `DatasetMaterializer.materialize` are gone. The tests now call the forms that production uses, with `nil` for the course seed and the deal number, as the removed forms passed (#3234).

### Removed

- **`TestProperties.runnerSanitized()`.** Only tests called this wrapper. Tests now call `runnerManifest().testProperties`, which gives the same manifest. The runner wire form does not change (#3234).

### Fixed

- **A long value no longer runs under a list row's pill.** An image digest in
  the admin Deployment history ran under the Result pill and the time. The name
  and details column of every `.section-items` list now wraps an unbroken value,
  and the Overview's drag-handle track is wide enough for its grip.
  The visual harness now captures the Deployment page with long values, and
  fails on any text that runs past its table cell at 320 and 1280 px.

### Fixed

- **The Deployment history's Result pill sits after the title on a phone.**
  Its cell lacked the `item-status item-grade` classes that other
  `.section-items` lists put on their value cell, so at phone width the pill
  sat between the tile and the title. It now sits at the right of the title,
  as in the other lists. On a desktop the pill now right-aligns in its column,
  as every `.item-grade` value does.

### Fixed

- **The Deployment history's Result pill stays in its column.** At desktop
  width the Result column was 5rem, so the "rolledback" pill ran about 7px past
  its cell and "recovered" about 5px. The column is now 6.5rem wide on this
  list only. The visual-regression fixture now has a "rolledback" and a
  "recovered" row, and the cell-overrun check measures a pill by its box, not
  only by its text.

### Changed

- **The deploy mode is a radio group on the admin Deployment page.** It was a list of the three modes with a "Switch" button on each row except the current one, which a badge marked. Now the current mode is the checked radio, each mode has its one-line summary, the default says "(default)" in its name, and one "Save mode" button asks before it sends the request.

### Fixed

- **The neutral `.tier` badge shows in dark mode.** Its fill was `--gray-100`, which dark mode sets to the page surface, so "Current", "Approved" and every other bare badge read as loose words. It now uses `--badge-neutral-bg`, one step up in dark mode and unchanged in light.

### Changed

- **The admin Deployment page alerts on a failed database upgrade.** A failed or
  rolled-back PostgreSQL upgrade shows an error banner on the held card, or above
  the running card when nothing is held. The upgrade warning is one sentence and
  still shows while the release notes are missing or stale, the approve note says
  the approval upgrades the database first, and a long value on the running card
  (a log path) wraps at phone width.

### Fixed

- **The Deployment page no longer invites the same request twice.** A request waits for the deploy daemon's next poll, up to five minutes, and until then the page showed the old mode, so on 2026-11-18 the same mode change was sent four times. Now a waiting mode change is shown checked, with a note that the deployer applies it at its next poll; a waiting approval shows as approved; a mode, pause or resume that repeats the last waiting request of its kind, or an approval already waiting, is not written again; and saving the mode already in force sends nothing.

### Added

- **A Coming next card on production's Deployment page.** Production's deployer still never deploys a pre-release on its own, in any mode. It now offers the newest one (`v0.X.0-rc.N`) on the admin page, with its notes and the `minor-release` pull requests it carries, and deploys it only when an admin types its version and approves it. While production runs an approved rc, the release that follows it in the same minor waits for approval in `gated-minors`, because it carries whatever merged after that rc. `get_deploy_status` reports the offered pre-release (`prereleaseVersion`). See "Approving a pre-release on production" in `docs/release-gate.md`.

### Fixed

- **An approved pre-release with no image no longer holds production's deploys.** If the image of an rc approved on the Deployment page is still not deployable after two hours, production's deployer drops the approval, records `approve expired` in the deploy history, and deploys releases as usual. The rc stays offered on the Coming next card, so an admin can approve it again once its image exists.

### Changed

- **The held release's notes read as notes on the admin Deployment page.** Each release is a card, and each category (Changed, Fixed) is a small heading above its own list, where before it was a bold bullet of one flat list. The bullets sit inside the text column instead of hanging outside it. The contract changes and the approval form are padded cards too (`.card--padded`), and the contract-change list no longer repeats its heading as a badge on every line.

### Added

- **The deploy daemon upgrades PostgreSQL before a release that needs it.** A
  release declares its PostgreSQL major in `deploy/db-target-major` (now `18`).
  When it is higher than the running one, the release waits for approval in
  every mode, and the approval runs `scripts/db-major-upgrade.sh` and then the
  blue-green deploy. A failed upgrade rolls back, deploys nothing and waits for
  a new approval; an interrupted one is rolled back with `--recover` when the
  daemon starts. The admin Deployment page warns on the held and Coming next
  cards, `get_deploy_status` reports the running and declared majors and the
  upgrade state, and a failed upgrade fires the `deployerUnhealthy` alert
  (#3149).

### Security

- **The images no longer carry the base image's unused `pebble` binary.** The `ubuntu:26.04` base ships Canonical's pebble service manager as a loose file that no package owns, so no `apt-get upgrade` patches it. Its Go standard library (1.27.3) has CVE-2026-97054 (HIGH), which failed the image vulnerability gate on every Docker build. Nothing in Chickadee runs pebble, so the runtime stage deletes it.

### Removed

- **scipy and statsmodels are no longer in the browser Python kernel.** They,
  and `openblas`, `patsy` and `six`, which only they needed, were about 27 MB of
  a ~69 MB environment, roughly 40% of every Python kernel boot, and no course
  needed them in the browser. A browser-graded test that imports either one is
  now refused when it is saved, and a student notebook that imports one gets
  `ModuleNotFoundError` in the editor. Worker-graded assignments are unaffected:
  they run on the runner's own Python. #3122 revisits the decision before the
  next minor.

### Changed

- **The browser grading cells are part of the student contract.** The four
  grading cells (`Public/python-grading-shared.js`,
  `Public/r-grading-shared.js`, `Public/lua-grading-shared.js` and
  `Public/octave-grading-shared.js`), the shared exit-code mapping
  (`Public/grading-shared.js`) and the kernel boot
  (`Public/xeus-kernel-shared.js`) decide how a browser-graded test is run and
  scored, so a change to them now ships only in a minor
  (`scripts/contract-paths.txt`, `docs/release-gate.md`).

### Changed

- **The browser JS tests use the shared settle helper and fake clock.** Fifteen `.mjs` suites that settled promise chains with real `setTimeout(0)` turns or counted `Promise.resolve()` loops now call `flushMicrotasks` from `support/dom-stub.mjs`, and the freeze-watchdog and workbench-poll suites drive their timers with the shared `FakeClock`; suites whose code under test schedules a real timer keep their `setTimeout` turn.

### Changed

- **The xeus kernels are built from locks, and two builds give the same
  bytes.** `scripts/lock-kernel-envs.py` locks each
  `Tools/jupyterlite/environment-*.yml` into `Tools/jupyterlite/locks/`, naming
  every package file by URL and sha256. `scripts/build-jupyterlite.sh` installs
  each kernel from its lock at a fixed path and never solves, so a rebuild no
  longer upgrades every package. The kernel binaries no longer carry a random
  build directory, every package archive is written without a time or an
  owner, and the build's task database no longer survives between builds. A
  pull request run of the re-vendor workflow now fails when the committed
  kernels are not exactly what the locks build. Publish mode locks again
  before it builds. `scripts/lock-kernel-envs.py --check` runs in the
  JupyterLite job.
- **The JupyterLite toolchain is installed with hashes.**
  `Tools/jupyterlite/requirements.in` holds the pins, and `requirements.txt` is
  compiled from it by pip-compile, with every package, transitive ones
  included, pinned and hashed. CI installs a pinned micromamba (2.10.0),
  checked by sha256, in place of `latest`.
- **The first re-vendor after this change rewrites every kernel archive once.**
  Archives keep their names unless the build already renamed them; only the
  time and owner inside each one change. Boot-time behaviour is unchanged.

### Changed

- **The classmate chooser reads five columns, not whole submissions.** `latestStudentSubmissionsByUser` picks each student's newest complete submission and its id, owner, time, filename and path in one SQL statement, as a `LatestStudentSubmission`, instead of loading every picked row as a full model with its materialization blob. It runs on the claim path of every class activity job.

### Fixed

- **The live board's 304 tests no longer flake.** The refresh reads its time from the app's clock (`LiveBoardClock`), which the tests pin, so two refreshes of an unchanged board share one 30-second ETag bucket. Production still reads the wall clock.

### Changed

- **A Python test no longer rebuilds matplotlib's font cache.** The sandbox gives each test script an empty home directory, so matplotlib found no font cache and parsed every font on the runner again in every test whose submission imports `matplotlib.pyplot`, inside the test's time limit. The runner image now builds the cache once, and the Python bootstrap copies it into the fresh home directory before the submission loads. On the runner image this cuts the `pyplot` import from about 348 ms to 260 ms per test, so a 36-test pandas and matplotlib assignment spends about 3 s less per submission. A runner outside the image keeps the old behaviour, and a cache that does not match the installed matplotlib is rebuilt by matplotlib as before.

### Changed

- **MCP test helpers live in one kit.** The OAuth PKCE and consent helpers that five suites copied now live in `Tests/APITests/MCPOAuthTestKit.swift`, and the hand-built MCP tool and admin tool contexts use `mcpContext` and the new `adminMCPContext`.

### Changed

- **Parallel test files are merged into the suite for their subject.** Twenty-four test files that the nightly steward added next to an existing suite, because it could not edit that suite, now live in that suite's file (as more tests in the same suite where the shape and traits match, else as a second suite that keeps its own traits), and five "Gap"-named files that were the only suite for their subject now carry a subject name; no test was added, removed or changed.

### Changed

- **The get_runner_detail tests join the admin MCP tool tests.** `GetRunnerDetailToolWallTests` is now a second suite, `GetRunnerDetailToolTests`, in `AdminMCPToolsTests.swift`, with its own time limit.

### Changed

- **Sixth migration consolidation round.** Eleven column migrations are folded into their `Create*` files: `AddActivitySessionNetworks`, `AddActivityStandingGroup`, `AddTournamentRunGroup`, `AddCompositeContributionGroup`, `AddClassCoverageRunGroup`, `AddCourseAchievements`, `AddContentItemAssignment`, `AddAssignmentType`, `AddSectionDefaultAssignmentType`, `AddCourseDatasetFormat` and `AddWardrobeUnlockSource`. The four one-time data migrations are deleted: `CollapseUserRoles`, `StripStarterNotebookOutputs`, `MoveLearnSectionCategoryToGroupSet` and `BackfillAssignmentType`. A fresh database gets the same schema in fewer steps. A database that already ran these migrations does not change, because Fluent ignores the history rows of migrations that are no longer registered. A database that has not run them must first start once on a release that still has them, such as v0.5.989. `RequireAssignmentSlug` and `DropCoveredIndexes` are new in this release and stay standalone.

### Changed

- **The mutation trend docs describe the equivalent-mutant ledger.** `docs/mutation-trend.md` now says that the trend's survivor count leaves out recorded equivalents, so a 100% score means the survivor queue is empty, not that every mutant was killed. It adds what the weekly sweep covers (`RunnerCore`, `Core` and `Worker`, not `APIServer`) and names a wrong ledger entry as a way the score can mislead. `trend.py`'s backlog note and `docs/mutation-triage.md` now say the same.

### Security

- **The notebook source route checks `submissionID`.** The route now accepts
  only the ID of a submission of this assignment that the caller may open, as
  the notebook page already did. Before, an unchecked ID went into a file path
  and could reach a file outside the caller's folder.

### Changed

- **Two npm development dependencies move to their newest patch within the declared ranges.** `minimatch` (under ESLint, at the repository root) goes from 11.0.8 to 11.0.9, and `axe-core` (under the visual-regression tool) goes from 4.14.0 to 4.14.1. Only the lockfiles change; no range changes, and nothing that ships to a student browser.

### Added

- **Health alert for a changed database collation version.** The new
  `collationVersionMismatch` rule fires when the database's collation library
  (glibc or ICU) no longer matches the version its indexes were built with,
  which a new image under the floating `postgres:18` tag can cause. Text
  indexes can then miss rows or admit duplicates; the alert names the fix
  (`REINDEX DATABASE`, then `REFRESH COLLATION VERSION`).
- **Guard against VIRTUAL generated columns.** PostgreSQL 18 makes a generated
  column VIRTUAL unless the migration says STORED; `GeneratedColumnStorageTests`
  fails on one that is not listed with a reason.

### Changed

- **Claude Code web sessions test on the PostgreSQL major production runs.** The
  session hook installs the major named in `deploy/db-target-major` (18) when
  the sandbox lacks it, and rebuilds a test data directory left by another
  major. Sessions had been running the suite on PostgreSQL 16.
- **The least-privilege MCP role script hashes its password with SCRAM-SHA-256
  explicitly**, whatever the server's default.

### Removed

- **Unreachable fallbacks.** The Swift fallbacks for a database without SQL are gone from the student submission aggregates, the admin runner load series and the pending-queue read of the health alerts. The server runs on Postgres only, so these paths ran only in tests. The health-alert sweep no longer has a branch for advisory (`info`) rules, because no rule has that severity. Also removed: the " / " title join in the unclaimable-jobs rule (a unique constraint allows one assignment per setup), an unreachable DNS refusal in the support-file URL fetcher, and the unused `POST` verb in the BrightSpace client. Behaviour does not change.

### Changed

- **The xeus kernels are re-vendored to their channels' current builds.**
  `.github/workflows/revendor-kernels.yml` locked the unchanged
  `Tools/jupyterlite/environment-*.yml` files again
  (`Tools/jupyterlite/locks/`), rebuilt `Public/jupyterlite/` from the new
  locks and verified it before this pull request was opened.

### Fixed

- **A runner's check-in writes its freshness once per minute, not once per slot.** The slots of one runner check in at about the same moment. Each read the same aged profile row and saved every column of it again. Production ran one such write per runner about every 22 s, against the 60 s debounce. Now an unchanged check-in updates only `last_seen_at`, and only when the stored value has aged, so the first slot's write lands and the others change no row. `last_registered_at` now moves only when a runner registers or changes its profile or name.

### Changed

- **Shared enrollment, user and zip fixtures in the API tests.** `makeTestEnrollment` takes an optional per-course `role`, and the private copies of it, of `makeTestUser`, of `makeTestCourse`, of `writeSetupZip` and the pass-through `arMakeZip`, `ahMakeZip` and `makeZipAt` aliases of `writeZipFixture` are gone, so each fixture has one definition.

### Changed

- **One log capture and one forwarding database for the API tests.** Thirteen private capturing log handlers become `CapturedLog` (`Tests/APITests/LogCapture.swift`) and seven private forwarding Fluent databases become `ForwardingTestDatabase`, which re-wraps its transactions and connections so a refusal rule reaches nested work.

### Changed

- **Two oversized test files are split along their seams.** `CourseBundleTests` becomes export, import validation, import records and round-trip suites that share `CourseBundleRouteFixtures`, and `AdminRoutesTests` keeps its core routes while user deletion, course management and the runners tab move to their own suites that share `AdminRouteFixtures`; every test moves unchanged.

### Changed

- **The notebook web-route tests are split by section.** `NotebookWebRoutesTests` (2,300 lines) is now four suites, for page access, the editor save, the template view and the remaining routes, which share one `NotebookWebRoutesFixture`; every test is unchanged.

### Security

- **SSO login checks the ID token's nonce, authorized party and issue time.** The login now sends a fresh `nonce` and refuses an ID token that does not carry it back, an `azp` that names another client (or a multi-audience token with no `azp`), and an `iat` more than five minutes in the future (OIDC Core 3.1.3.7). The test of a callback with no code now reaches the missing-code check instead of stopping at the state check.

### Security

- **Course bundle import checks content item links.** The import now applies the
  same link rule as the content item form and MCP. A bundle with a content item
  link that is not http(s) or site-relative, for example a `javascript:` link, is
  refused before anything is saved, and the error names the item and the link.

### Fixed

- **A failed assignment clone no longer leaves a setup row.** The web clone route (`POST /instructor/:assignmentID/clone`) now runs the clone in one database transaction, as the course clone does. A clone that failed after it saved the new `test_setups` row used to remove the copied files but keep the row with no zip (#3214).

### Fixed

- **A content item keeps every file that an instructor selects.** The file input on the add-material form and on the edit form of a content item had the bare name `attachmentFiles`. The server decoded several parts with that name as one file, so only the last file was stored. Both inputs are now named `attachmentFiles[]`, and each selected file is stored in order.

### Fixed

- **A refused upload on content item create no longer keeps the item.** The web create handler (`POST /instructor/content-items`) now checks every attached file before it saves the item, and removes the new item if a file write fails. A refused upload used to return 400 but keep the item with no attachments (#3214).

### Security

- **Course content links refuse protocol-relative URLs.** A content item link
  that starts with `//` or `/\` linked off the site, but the site-relative
  check accepted it. The web form and the MCP content item tools now refuse
  it with the same error as a `javascript:` link.

### Changed

- **One course-delete route test.** `DeleteCourseCoverageTests` and `DeleteCourseDatasetDealsTests` are folded into one test in `StudentWorkDeletionCoverageTests`, which deletes a course through the admin route and checks that another course's coverage and deal rows stay.

### Changed

- **Test the copied-solution source for a declared language and a zipped solution.** `ClonedSolutionSourceTests` now checks that a copy of an R assignment writes `solution.R`, and that a solution stored as a zip is read for the notebook inside it.

### Changed

- **Test where the runner writes an extracted notebook.** `SubmissionNormalizerEdgeCaseTests` now checks that an extracted notebook keeps counting past a taken numbered name (`hw.extracted.2.py`), and that a notebook saved under another extension in a folder extracts in that folder.

### Changed

- **Tests for uncovered instructor and admin routes.** New tests cover `GET` and `PUT /instructor/:assignmentID/global-variables` (a save by a TA, a refused save, a student), `GET /instructor/metrics/cards` (only the active course counts; no active course gives no windows), `PUT /instructor/new/draft/suite` and `DELETE /instructor/new/draft/scripts/:filename`, and the banner that each Deployment page notice shows. No product code changed.

### Changed

- **Tests for uncovered MCP tool and dispatcher paths.** New tests cover the `author_script` refusals (a generated script, a graded test sent as a support file, a grader-only file on a browser-graded assignment) and the grader-only mark and unmark, the `move_suite_item` refusals for an unknown item and its no-op move, the `preview_personalization` fallback to the acting account's own seed, the resource-method scope and missing-URI refusals, a `notifications/initialized` call that has an id, and the audit target rules. No product code changed.

### Changed

- **More tests for the notebook and JupyterLite contents routes.** The notebook
  routes now have tests for an unknown setup, a reset with no assignment or no
  starter, and the closed gate on the source route. The contents routes now
  have tests for text and base64 file content, folder order, a missing file or
  folder, a path above the drive, a student path that steps out of its folder,
  and an unenrolled student's read-only copy.

### Changed

- **Tests for six more uncovered paths.** New suites cover the deploy state folder (history order and limit, a bad history line, a failed request write), the position fallback that restores personalized notebook cells, the Racket call context and per-student preamble, the Octave rule that the first omitted argument ends the list, the pandas `ignoreIndex: false` mode, and the runner fleet duration and size formats. No product code changed.

### Changed

- **Tests for seven more uncovered paths.** New suites cover the pattern-family header refusals (family id, case key, blank label, duplicate variable and parameter names), the differential, return-type and performance-threshold case checks, a family or notebook check that depends on an unknown family, the C++ call context (an omitted argument ends the list, a variable reference, no input, a family variable that hides a section variable), notebook substitution on input that is not a notebook, the one-file-or-many multipart decoder, and the stored-filename fallback. No product code changed.

### Added

- **Tests for the LEARN admin routes, course binding and instructor connection.** New suites run the admin Valence callback, the pasted-key and connection-test routes, org-unit verification, grade-item auto-mapping and the instructor connect step against a scripted D2L, with no network.

### Changed

- **Tests for seven more uncovered paths.** New suites cover the runner compatibility reasons (no profile, a platform mismatch, a version that does not parse), the manifest helpers on a manifest that does not decode and on an unknown grading or submission mode, the partial-credit label on a hidden test, the requirement suggestions from the entries of a test setup zip, the hidden-tier filter on a test cell that names no tier, the bundled-solution link in the Files panel, and the section grouping and order tie-break of the assignment lists. No product code changed.

### Added

- **Tests for the instructor LEARN routes and the LEARN group sync.** New suites drive the BrightSpace tab actions (connection test, connect, take over the sync identity, bind the org unit, the grade-item feed, auto-map, reconcile now) and the "Check against LEARN" route against a scripted D2L, and cover the group-sync sweep loop and its monitor. No product code changed.

### Changed

- **Tests for the unclaimable-jobs read and the database statement statistics.** New suites cover how the unclaimable-jobs health rule reads its jobs (pending only, the minimum wait, the retest time, the stored runner profiles, the assignment requirement, and the names of the blocked setups), and how `QueryStatistics` checks for pg_stat_statements, creates the extension at startup, and reads the statement rows, totals and reset time. No product code changed.

### Added

- **Tests for compute-expected and the global-inputs refusals.** New suites cover the `compute-expected` route (its refusals, a real Python solution call, and an undefined function in every language) and the `GlobalInputsService` validation and save-time evaluation errors. No product code changed.

### Changed

- **Tests for the coverage section and the notebook scaffold.** New suites cover the instructor's class-coverage rows for a contribution assignment (suite order, uncovered items, a covered item no longer in the suite, a finder with no account, the slots of a class composite), the class-corpus coverage wording, and the one-shot section scaffold from a solution notebook (a fresh setup, a non-Python language, and the setups it must leave alone). No product code changed.

### Added

- **Tests for the data-export, stuck-submission and LTI grade sweeps.** New suites cover what the data-export reaper deletes and keeps (including a zip it cannot delete), the export generation failure, cancel and zip-replace paths, the stuck-submission and AGS sweep monitors, and the AGS rows the sweep deletes or drops without a score.

### Changed

- **Tests for the health-alert monitor and its database rules.** New suites cover which alert webhook URL wins (the admin override, the saved file, the environment value) and that an override is saved and cleared, a test alert whose page is refused, the cap on the recent-firings list, a sweep that records a failed page, pages once inside the cooldown and records the resolve, the boot time stamp when alerts are off, the system-failure rate over the most recent grading jobs, the BrightSpace alert's list of failing assignments, and an unreachable database that stops the rules that need it. No product code changed.

### Added

- **Tests for the authoring snapshot loader and the assignment version store failure paths.** New suites pin what `check_assignment` loads (notebook cells, a missing setup zip, the variant batch behind the student-data wall, one expression evaluation per variant seed) and how version recording and blob reclamation fail safe.

### Changed

- **Tests for the refusals of the support-file URL fetcher.** A new suite covers the error text that an agent reads for each refusal, a URL that does not parse, a host that the client would read differently from the checked host, the real resolver on `localhost` and on obfuscated numeric hosts, and `fetch` and `fetchData` refusing a loopback or cloud-metadata host before they connect. No product code changed.

### Added

- **Tests for the runner start command and the job cgroup fallback.** New worker tests start `chickadee-runner` end to end (an invalid API base URL, a missing secret, a start that drains on SIGTERM), check the sandbox-on startup checks, and check that a command whose job cgroup cannot be created is still graded and leaves no cgroup behind.

### Changed

- **Tests for the LEARN roster sweep and the BrightSpace sync bookkeeping.** New suites cover the course loop of the roster-readiness sweep (a course with no org unit, an identity that does not resolve, a classlist read that fails, the summary log line) and its monitor, and the failure paths of the grade-sync bookkeeping: a lost row save while a failure is recorded, a lost sync-log row, the "Sync now" requeue of errored overrides and removals, and the background sweep that "Sync now" starts. No product code changed.

### Added

- **Tests for the BrightSpace sync sweep and the deadline monitor.** New tests cover the classlist-outage fallback to the student-number lookup, a pending override whose student also has a pending result, the chunking of large `IN` filters, one tick of the grade-sync and deadline monitors, and the group-session refusal text.

### Changed

- **Tests for the new-assignment draft solution and suite actions, and the runner load fallbacks.** New suites cover the draft actions that create a blank solution, copy the assignment notebook into the solution, upload, clear and refuse a solution for an upload-only language, and rebuild the suite from uploaded files with the grading mode of the chosen type. Other new suites cover the tie rule of the peak runner load and the Swift fallbacks of the runner load and time-series summaries, which must agree with the SQL path. No product code changed.

### Added

- **Tests for the notebook draft-backup notice and the per-group tournament control.** New suites render the notebook body from a notebook context (the kept-draft notice, the task outline and guide, the iframe flags) and read the instructor submissions page for an activity that runs once per lab group, with and without lab groups.

### Changed

- **Tests for the notebook working-copy store.** New suites cover the refresh that keeps a copy differing only in its outputs and rewrites a changed one, the template view that seeds from the stored starter and not from a submission, a submission that is not a notebook, the personalization fallbacks (a manifest that does not decode, a failed substitution, expressions with no seed, an expression that raises), the refusals when a past submission is opened, and the logged failures of a support-file link and a shared-dataset link. No product code changed.

### Added

- **Tests for the instructor dashboard, Groups tab and grades CSV.** New suites pin the exact grades CSV columns, order and escaping, whose rows each export holds, the Groups tab refusals (another course, a TA, a bad form, a LEARN set), the status and open refusals, the cross-course reorder refusal, and the unpublished-setup delete with its files.

### Changed

- **Tests for the test-setup routes.** A new suite covers the upload refusals (a manifest that is not JSON, a browser setup with no notebook, a worker setup with no suites, a zip that does not open), the flat notebook that a browser upload stores, the setup zip download (not found, a student refused, the instructor served), every refusal of the support-file download and the file it serves, and the notebook save (an empty body, a body that is not JSON, a setup that already has a notebook path). No product code changed.

### Added

- **Tests for diagnostics failure paths and the leaderboard builders.** New suites check that a failed diagnostics write logs one warning with no student identifier, that the queue-depth fallback counts what the SQL count does, and that the leaderboard ranks highest first with ties, hides names from students, and shows a superseded bracket and a union viewer with no submission correctly.

### Changed

- **Tests for the admin course and runner routes.** New suites cover the refusals of the admin course routes (a blank create form, a delete of a course that is not archived, bad ids, an unknown per-course role, a role change for a user who is not enrolled, an unknown user, a CSV enroll into an archived or unknown course, a student who posts to an admin route), the course-page unenroll and the CSV enroll, the LEARN org-unit binding on the course edit form, and the runner detail page for a pruned or unknown runner, the time-limit note, the cache hit rate and the capability tags. No product code changed.

### Added

- **Tests for the runner-facing API gaps.** A new suite covers the 409 for a workerID that another host holds, the language gate refusing a runner end to end, the download base URL order (configured URL, forwarded headers, Host header, bind address), unsigned heartbeat and result requests that store nothing, the class corpus and best-effort result kinds, and the claim on a store without SQL. No product code changed.

### Changed

- **Tests for the staff per-student pages and actions.** A new suite covers the per-student submissions page (section grouping, a class-record badge and a disabled one, the jump badge from the prior attempt), the 404 for an unknown course and for an assignment of another course, the refusal of an extension with no valid date, the per-student notebook reset and its refusal when the setup has no starter, and the 403 for a course student and for staff of another course. No product code changed.

### Added

- **Tests for tournament opponent choice, the sweep lease and validation runner autostart.** New suites cover the opponent a tournament match job stages (never the submitter, a superseded upload or a student of another course), the claim failure when a download link cannot be built, the periodic sweep tick without the lease or with a failed lease check, the sweep lifecycle handler, the sidecar a cloned validation carries, and the local-runner autostart branches of the validation runner probes.

### Changed

- **Tests for the uncovered paths of the runner prepare phase.** New suites cover the download of a submission opponent (single and matrix) before it is staged, the extraction of an archive submission and the submission entry limit it applies, the starter-notebook cleanup, the extract-to-source arm of the submission normalization (the refusal of protected files and the student-module hint), and the timing of a successful make step. No product code changed.

### Added

- **Tests for the runner job paths and submission staging edges.** New suites drive whole jobs through the runner against a scripted server and check what it reports: a seeded job, per-test time limits, a matrix job and its match rows, a missing script, a suite with no scripts and a failed `make` step (both a collection-level build failure), retried and terminal poll errors, and two non-HTTP download failures. Staging tests cover the free-space probe, merges from a missing or linked source, the last Python heuristic, and the `WorkerDaemonError` messages.

### Changed

- **Tests for the refusals of the SSO login routes.** A new suite covers an authorization URL that cannot be built, a callback with a valid state but no code, a token endpoint that refuses every request shape or answers with a body that does not decode, the fallback to the client-secret-post request shape, an expired ID token, an ID token signed with an untrusted key, an ID token from another issuer, an SSO username that a local account already holds, the display-name fallback to given and family name, and the audit entry for a role change from the admin allowlist. No product code changed.

### Added

- **Tests for the login lockout, the login rate limit and the roster refusals.** Two new suites cover the per-IP 429 of the login rate limit and its reset when the minute passes, the per-username lockout and its reset when the window passes, the case-insensitive lockout key, the last X-Forwarded-For entry as the rate-limit key, the stale-row sweep, the IdP end-session return address on logout, a TA and an instructor of another course refused every roster change with the roster unchanged, the per-course role change, the last-instructor guard, and the malformed-id and missing-row refusals of the roster routes. No product code changed.

### Changed

- **Tests for the BrightSpace API client.** New suites drive the real D2L client against a scripted HTTP client. They cover the API version pin, cache and fallback, the one clock-skew retry after a timestamp error, and how each read and write maps a refusal to its own error: the user lookup, whoami, the org unit and grade item reads, the grade push and clear, the paged classlist and the group readers. No product code changed.

### Added

- **Tests for content items and the AI-feedback wall.** New tests cover content-item attachment uploads, refused link URLs and ids, the course scope of the MCP account, and the two AI-assisted feedback gates: no MCP path sets a gate, clone does not carry one, and written answers come from a zipped submission's notebook.

### Changed

- **Tests for the Swift fallbacks of the student submission aggregates.** A new suite reaches the four non-SQL fallbacks of the dashboard and roster loaders (latest submission and attempt count per setup and per student, and the best grade per setup and per student) through a database wrapper that is not an SQL database. It checks the latest-pick order and its tie-break, the scoping to student attempts, the 0% rule of each fold, the 99% cap on a partial mark, and that each fallback gives the same answer as the SQL path. No product code changed.

### Added

- **Tests for the admin gate and the runner-detail diagnostics tool.** New suites check that a course instructor who is not a deployment admin is refused every admin page and form, the role, alert-webhook and test-alert refusals, and that `get_runner_detail` on the admin diagnostics MCP refuses a blank runner id, a call without `diagnostics:read` and a non-admin, resolves a runner known only by snapshots, and never returns per-job rows or a student identifier. No product code changed.

### Added

- **Tests for three authoring paths.** New suites cover the section-inputs route of a published assignment (names checked in the declared language, an expression refused without a language, the TA, student and other-course gates), the language a new-assignment draft declares (each language, "none", upload-only, an unknown value, the notebook scaffold, resuming a draft from another course, and the publish that keeps the draft's sections), and the failure paths of the authoring service that remove the files they wrote. No product code changed.

### Added

- **Tests for section inputs, the coverage fallback and achievement row refusals.** New suites cover the section expression checks and save-time evaluation of `SectionInputsService`, the plain-database path of the class and lab item coverage, and the achievement editor refusals that no test reached. No product code changed.

### Added

- **Tests for the UW important-dates cache, the GitHub installation listing and the configuration summary.** New suites drive the UW dates fetch and its 24-hour cache with a scripted client, the paging and error mapping of the live `installationByAccountID` call, and each optional line of `AppConfig.logSummary` with its secrets redacted.

### Changed

- **Tests cover more manifest and enrollment edits.** New tests check that an edit of a deleted setup is not found, that a grader-only mark is added once and removed, that an unknown grading or submission mode is refused, that both language writers refuse to make browser grading effective on an Assignment, that a malformed username in a roster is reported and not recorded, and how a failure-detail setting is parsed.

### Changed

- **Tests run each reaper monitor's sweep.** Ten periodic monitors (audit log, diagnostics prune, login attempts, sessions, stale data exports, client diagnostics, activity events, worker nonces, MCP OAuth records and class-goal achievements) now have a test that runs one sweep through the monitor and checks what it removed or wrote.

### Added

- **Tests for the runner's retry-delay range, stale-claim results and zipped opponents.** New tests check that a retry delay outside 0 ms to one hour falls back to its default and is logged, that a result the server refuses for a stale claim is dropped with its log event, that a zipped champion submission is extracted for a match, and the two error descriptions no test read. No product code changed.

### Added

- **Tests for the runner's script launch failure, its 1 MB output cap and executable helpers.** `ScriptExecutionTests` (renamed from `ScriptExecutionGapTests`) now checks that a launch that cannot start reports exit code 2 with its prefix, and that output over 1 MB is cut at the limit, marked once, and does not stop a chatty script from finishing. `ScriptInvocationTests` checks that an executable file of unknown type runs as itself. No product code changed.

### Fixed

- **Failure masking, the submission diff and the notebook scans split CRLF lines on every platform.** In Swift "\r\n" is one character, so splitting on "\n" did not split CRLF text on Linux and left a "\r" on each line on macOS. Student code can print CRLF, and the `actualOnly` failure mask then kept a whole message as one `got:` line, with the expected value. A CRLF student file also diffed as one changed line, and a CRLF notebook cell lost its section heading and its later definitions. A new Core helper, `textLines`, splits on CRLF, LF and CR. These sites and the UW important dates parser use it.

### Changed

- **Dependabot: remove the expired untarjs 5.4.0 ignore.** The entry held back a broken release until 2026-11-12. The lockfile now resolves 5.4.1, and Dependabot does not move a package down, so the entry no longer has an effect.

### Changed

- **Enrollment contract checks that a refusal changes nothing.** The MCP enrollment-denial contract now compares every row of the target course before and after each refused call, so three per-tool copies of that check are gone.

### Fixed

- **A refused attachment on MCP `create_content_item` no longer keeps the item.** The tool now fetches and checks every attachment before it saves the item, and removes the new item if a file write fails after the checks. The cheap checks (the https rule and the file type from the URL) run on every attachment before the first fetch. A refused attachment used to return an error but keep the item with no attachments. `update_content_item` still keeps its edit when an attachment is refused, but it now writes no file until every attachment is fetched and checked.

### Changed

- **Tests for four mutation survivors in the personalization helpers.** A steward mutation run on six pure files in `Sources/APIServer/Utilities` found four survivors in `PersonalizationPlaceholders` and `PersonalizedCellRestoration`. A new suite, `PersonalizationTemplateHelpersTests`, kills each one. No product code changes.

### Changed

- **Tests for nine mutation survivors in the assignment-type rules and the personalization substitution.** A steward mutation run on five pure files in `Sources/APIServer/Utilities` found six survivors in `AssignmentTypeRules` and three in `PersonalizationSubstitution`. Two new suites, `AssignmentTypeRulesProseTests` and `PersonalizationSubstitutionSectionTests`, kill each one. No product code changes.

### Changed

- **Database-free tests for the live board ETag, from a mutation run on five more APIServer helpers.** A steward mutation run on `DeployMode`, `DeployReleaseNotes`, `RunnerVersionReport`, `TierFilter` and `LiveBoardETag` in `Sources/APIServer/Utilities` found no survivor in the first four. `LiveBoardETag` had only tests that need a database, so a new suite, `LiveBoardETagTests`, checks the tag without one. Its one survivor, the staff-or-student word swapped, cannot change any tag comparison, and `Tools/mutation/equivalent-mutants.json` records why. No product code changes.

### Changed

- **Tests for the support-file list, from a mutation run on six more APIServer helpers.** A steward mutation run on `ClientNetwork`, `SecretFile`, `SupportFileNames`, `WorkerClaimToken`, `FreshShortID` and `CourseRoleFloor` in `Sources/APIServer/Utilities` found one survivor: `currentSupportFileNames` had no test, so its filter could keep a suite script as a support file and no test failed. A new database-free suite, `SupportFileNamesTests`, kills it. No product code changes.

### Changed

- **Boundary tests for the alert-summary wording.** A steward mutation run on four helpers in `Sources/APIServer/Utilities` (`AlertText`, `LanguageProse`, `GeneratedMessageVocabulary`, `AchievementSignalPresentation`) gave four mutants, and the existing tests killed all four. A boundary check by hand found that no test held a list of exactly five names, so "and 0 more" could appear in an alert summary without a failure. The new suite `AlertTextBoundaryTests` holds the list at the limit and the durations on each hour and day boundary. No product code changes.

### Security

- **The course-switch redirect no longer accepts a backslash.** The `next` value of the course-switch form refused `//host` but accepted `/\host`, which a browser reads as `//host`, so it could send a signed-in user to another site. It now uses the shared `isSafeLocalPath` check. The queued MCP sign-in return path had the same gap; no route can store such a value there today, but it now uses the same check. The editor-reset return path uses it too, in place of its own copy of the rule.

### Fixed

- **The runner no longer retries a download that cannot succeed.** A transport error that the same request cannot get past (a bad or unsupported URL, a missing or unreadable local file, a body over the size limit) now fails the download at once. Before, every `URLError` used the full download retry budget. Network, DNS and TLS errors stay retryable. The server sends only HTTP URLs, so production was not affected.

### Changed

- **Slowest suites in the CI summary.** Each Swift test lane now writes its 20 slowest suites, from the xUnit report, to the job summary. The step never fails the job.

### Removed

- **Non-SQL fallbacks in class activities.** The Swift fallbacks for a database without SQL are gone from the class and lab coverage writes, the leaderboard submission counts and the latest-submission read of the classmate chooser. They now throw `AppError.internalFailure`.

### Removed

- **Non-SQL fallbacks in diagnostics and admin reads.** The Swift fallbacks for a database without SQL are gone from the request timing series, the pending queue depth, the runner job counts, the admin assignment counts, the runner last-seen read, the user activity chart and the retention submission counts. The server runs on Postgres only, so these paths ran only in tests. They now throw `AppError.internalFailure`.

### Removed

- **Non-SQL fallbacks in grading.** The Swift fallbacks for a database without SQL are gone from the runner pending-work probe and pending count, the validation variant write, the submission status read, the best-grade reads and the BrightSpace pending flag of a grade override. They now throw.

### Removed

- **Non-SQL fallbacks in the remaining reads and writes.** The instructor submitter counts, grades export and submission timestamps, the BrightSpace sync flags, the LTI grade sync queue and the session user lookup no longer have a Swift path for a database without SQL. The single-use burn, the MCP upload claim and the refresh token rotation no longer answer "won" on such a database; they now throw.

### Changed

- **Swift package pins are current.** Twelve root-package pins move to their newest patch releases: async-http-client 1.37.1, jwt-kit 5.9.1, swift-asn1 1.7.5, swift-certificates 1.21.2, swift-crypto 5.1.2, swift-log 1.17.2, swift-metrics 2.13.1, swift-nio 2.105.1, swift-nio-extras 1.35.3, swift-nio-http2 1.46.1, swift-nio-ssl 2.37.7 and vapor 4.122.4. The `wasm/` pins were already current.

### Changed

- **The nightly steward may edit existing tests.** The test-edit hook lets a change through on a `steward/` branch, and the steward rules now say to extend the suite that already tests a type, and to move a private helper into shared test support instead of copying it.

### Changed

- **One multipart form helper in the API tests.** The private multipart body builders in five test files now call the shared `arMultipartBody`, and the repeated POSTs of a multipart form and of the student upload form now go through the new shared `postMultipartForm` and `wrPostSubmitUpload`. Each request keeps the same parts in the same order, and each test checks the same results.

### Changed

- **Shorter subprocess deadline test and plain test teardowns.** `BoundedSubprocessTests` waits 2.5 s instead of 3.5 s for its teardown check. The pattern-family fixture and the seed-pool tests tear their apps down through `withApp`; the two-app helper says why it cannot.

### Changed

- **Unused test imports removed.** Twelve API test files no longer import `Crypto`, which none of them used.

### Fixed

- **The UW important dates feed parses CRLF lines on Linux.** RFC 5545 requires CRLF line endings. In Swift "\r\n" is one character, so splitting on "\n" did not split a CRLF feed on Linux, and the parser found no events. The parser now splits on CRLF, LF and CR, so a standard feed gives its events in production.

### Security

- **The upload form checks course enrollment on submit.** `POST /testsetups/:id/submit` checked enrollment only through the assignment row, so a draft or a REST-uploaded test setup, which has no assignment row, took a submission from any signed-in user. The route now checks enrollment first, as the form page does.

### Changed

- **Sweep tests no longer poll on a wall clock.** `PeriodicSweepMonitor.sweepOnce` runs one leased tick and returns when it ends. Eleven sweep tests await it instead of starting the loop and polling every 25 ms for up to 10 seconds.

### Fixed

- **The Swift currency step records its exit status when the check is red.** GitHub runs `shell: bash` with `-e`, so a red check ended the step before it wrote the status. The step now turns `-e` off around the check, as `repeat-test.yml` and `mutation-probe.yml` do. This completes the fix for #3270.

### Fixed

- **The Swift currency issue names the right kind of red.** The check now sends its exit status to the report job in its artifact. Before, the report job read an empty job output and filed "cannot run" for a run that found 12 pins behind (#3270).

### Removed

- **The old test-app helper names are gone.** `withAssignmentRoutesApp` and `withWebRoutesApp` were pass-through names for `withTestApp`; their 865 call sites in 149 test files now call `withTestApp`.

### Fixed

- **Test apps no longer write state files into the checkout.** `makeTestApp` now puts the alert webhook file, the LTI tool key and the GitHub App secrets file in its per-app temporary directory, like the worker secret. Before, a test that saved the alert webhook wrote or removed `.alert-webhook-url` in the repository.

### Removed

- **Test-suite cleanup.** Removed seven per-tool MCP enrollment-denial tests that `MCPEnrollmentDenialContractTests` already covers, two scope-gate tests that `AdminMCPDispatcherTests` covers, and the Swift runner-bucket reference code (`RunnerBucketAccumulator`, `accumulateRunnerSnapshots`, `summarizeRunnerBuckets`) that only tests called. Zip and python tests now skip through host-condition traits instead of a silent `return`, and three suites gained time limits.

### Changed

- **Best-so-far rows and composite contributions are written in one
  statement.** The leaderboard rows, the ranked class records and a student's
  composite contribution used an existence check, a conditional update, an
  insert and a retry on conflict. Each is now one `INSERT … ON CONFLICT … DO
  UPDATE … WHERE` statement: two to four round trips become one, and the
  insert-then-catch path that the SQLite backend needed is gone.

### Changed

- **Worker tests share one daemon factory.** `Tests/WorkerTests/Support/DaemonTestSupport.swift` now holds the `NoJobPoller` and `NoopReporter` stubs and `makeTestDaemon`, replacing ten private copies across the worker test suites.

### Changed

- **WorkerTests is grouped by subject.** The runner's test files move into `Daemon`, `Grading`, `Matrix`, `Notebooks`, `RunnerProfile`, `Sandbox`, `Scripts`, `Submissions` and `TestSetupCache` folders, and the small `TestSetupCache`, `RunnerProfileDetector`, `SubmissionNormalizer` and `SubmissionStaging` fragments join their main suite's file.


