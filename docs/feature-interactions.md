# Feature interactions

Most Chickadee features act on the same few objects: a deadline, an
enrollment, a manifest entry, a test outcome. A change can be correct for one
feature and a defect in another feature that reads the same object. This
document is the map of those objects. For each object, it gives the features
that write it, the features that read it, and the rules that must stay true.

The `interaction-review` agent (`.claude/agents/interaction-review.md`) uses
this map as its checklist. A Claude Code session runs the agent before it
commits a change to `Sources/` or a `Public/*.js` file; CI does not run it.
Human reviewers can use the map in the same way.

## How to use this map

- A change **touches** an object when it does one of these:
  - It writes the object or reads it.
  - It changes the meaning or the default of the object.
  - It adds a new path that computes the object.
- The lists of readers are a start. They are not complete. Before you rely on
  a list, grep for the symbol.
- **Parallel paths** are the largest risk. A parallel path is a second place
  that computes the same value. When you change one, you must also change the
  other. Each section names its parallel paths.
- When a change adds a new shared object, add a section here in the same pull
  request.

Paths are relative to `Sources/APIServer/` unless they start with `Sources/`,
`Public/`, `Tests/` or `docs/`. This map names symbols, not line numbers,
because line numbers go out of date.

---

## Deadlines and visibility

### Assignment creation

- **Writers:** quick publish (`POST /instructor`), the new-assignment form
  (`GET /instructor/new`, `POST /instructor/new/draft`,
  `POST /instructor/new/save`), MCP `create_assignment`, a clone and course
  bundle import.
- **Rule:** creating an assignment is an instructor action. The web handlers
  call `requireActiveCourseForWrite(atLeast: .instructor)`, and MCP
  `create_assignment` calls `resolveCourseForWrite(atLeast: .instructor)`.
  Both go through `evaluateCourseWrite`, so the archived block is the same.
  A new creation path states the same floor.
- **Rule (#2742):** a setup or draft ID in a body or query string is checked
  against its own course, because the `/instructor` area gate sees only the
  active course. Quick publish refuses a setup that is not in the active
  course. The form (`?draftID=`) and the draft solution notebook need `.ta` in
  the draft's course, and the save needs `.instructor` write access there, as
  `loadDraftSetupForRead` and `loadDraftSetupForWrite` do. The save can move a
  draft into the active course only for an instructor of both courses, and
  not out of an archived course.

### The class deadline: `APIAssignment.dueAt`

- **Writers:**
  - `AssignmentAuthoringService` (the web edit and MCP `update_assignment`).
  - The new-assignment draft route.
  - Course bundle import.
  - A clone for a new term clears it.
- **Readers:**
  - The per-student resolvers in `Services/AssignmentDeadlineService.swift`.
  - The slip-day arithmetic in `Services/SlipDayStore.swift`.
  - The class-goal freeze in `AchievementEvaluationService`.
  - The wardrobe "early" rule in `WardrobeUnlockStore`.
- **Rules:**
  - Extensions start from the original `dueAt`. The n-th slip day gives
    `dueAt + n × extensionHours` (`docs/slip-days.md`, "The claim window").
  - The class-goal freeze reads the class `dueAt` and ignores extensions. This
    is intentional.
  - The wardrobe "early" rule also reads the class `dueAt` on purpose. If you
    change either rule to use the per-student deadline, that is a change of
    behaviour, not a fix.
- **Trap:** a change to `dueAt` after a student spent a slip day does not
  change the extension row. A later refund calculates the row again from the
  new `dueAt` (`docs/slip-days.md`, "Edge cases").

### The per-student extension: `APIAssignmentExtension.extendedDueAt`

- **Writers:**
  - The staff grant in `StudentCourseRoutes+History.swift`. It sets
    `grantedByUserID`.
  - Slip days: `SlipDayStore.upsertExtension` and
    `recomputeExtensionAfterRefund`. They set `grantedByUserID` to nil.
- **Readers:**
  - `studentExtensionDueAt`.
  - The dashboard batch load, `loadExtensionDueDates`.
  - `SlipDayStore.spend`.
  - The slip-day route, the GitHub submit context and the data export.
- **Rule:** an extension row with no unrefunded slip-day spends is a staff
  extension. In that case, the slip-day offer does not show. `spend` checks
  this again inside its transaction (`docs/slip-days.md`, "Staff extensions
  take precedence").
- **Trap:** staff can edit an extension that slip days made, and nothing
  detects it. A refund then overwrites the staff edit.

### The effective deadline: `laterDeadline` and `effectiveDueAt`

- **Definition:** the later of `dueAt` and the extension
  (`Services/AssignmentDeadlineService.swift`).
- **Readers:**
  - `releaseVisibilityDeadline`, when the release hold is off.
  - `isAssignmentEffectivelyOpenResolved`.
  - `postDeadlineRevealDeadline`.
- **Parallel paths:** the dashboard row (`WebRoutes+IndexRows.swift`) and
  `GitHubSubmitContext` calculate the same maximum by hand. They use extension
  dates from a batch load. The notebook toolbar's due line
  (`NotebookPageRenderArgs.effectiveDueAt` in `WebRoutes+Notebook.swift`) calls
  `laterDeadline` with the viewer's own extension.
- **Rule:** an extension sets only the deadline. A separate test,
  `studentHasActiveExtension`, decides if an extension is active. The
  submission gate, the dashboard gate and the dashboard filter all use it, so
  that they agree. Use this function. Do not write a fourth copy.

### Open or closed: `visibility`, `startsAt`, `deadlineOverrideActive`

- **Writers:**
  - The deadline sweep: `closeAssignmentIfExpired` and
    `openScheduledAssignment`. The sweep also runs when a student request
    arrives, in `requireOpenStudentAssignment`.
  - `AssignmentAuthoringService.applyOpenState`.
  - An MCP content edit that closes the assignment (`ContentEditClose`).
  - Bundle import. It keeps `deadlineOverrideActive` (#2166).
- **Readers:**
  - `isAssignmentOpenForUser`, through `isAssignmentEffectivelyOpenResolved`.
    Its callers are the submission, notebook, notebook guide and student data
    routes.
  - The dashboard. It calls `submissionGate(isStaff:)` separately.
- **Rules:**
  - An active extension opens submission again after a manual close.
  - An active extension does not override a future `startsAt`.
  - A close before the deadline, with no extension, stays closed.
  - A scheduled open does not occur until validation passes. See the "Lab 6
    incident" comment in `openScheduledAssignment`.
- **Planned input:** `docs/unlockable-labs.md` adds a prerequisite lock to
  this gate. The code does not have it yet. Put it in the shared gate, not in
  one caller.

### Visible to a student by state: `assignmentVisibleToStudentByState`

- **Rule:** the assignment is open. Or it is closed, its `dueAt` is in the
  past, and it has no future `startsAt`. A preview or a draft is never
  visible.
- **Readers:**
  - The dashboard.
  - `studentMayViewClosedAssignment` in `NotebookWorkingCopyStore`. It serves
    the closed-assignment gate and the dataset downloads.
  - `solutionVisibleToStudent`.
  - `ContentItemVisibility`, for the material attached to the assignment.

### Material attached to an assignment: `course_content_items.assignment_id`

- **Rule:** a content item with `assignmentID` set is not a section item. It
  renders as extra buttons on that assignment's row, and a student sees it
  only when the item is published and either the student can complete the
  assignment (`isAssignmentEffectivelyOpen`, an extension included; the
  dashboard row's `isOpen`) or the assignment is visible by state
  (`assignmentVisibleToStudentByState`, no future `startsAt`). Staff always
  see it.
- **Readers:**
  - The student dashboard (`buildIndexDisplayGroups`) and the instructor
    dashboard (`buildInstructorSectionItems`), which draw it in the row.
  - `ContentFileRoutes`, which hides its hosted files from a student until
    then.
  - `SortOrderRenumbering`, which leaves it out of a section's item count and
    refuses its id.
  - `list_content_items` and `attach_content_item`
    (`attachedAssignmentPublicID`).
- **Writers:** the material edit form's "Show on" select and MCP
  `attach_content_item`. Both resolve the target with
  `CourseContentService.attachTarget` and write with
  `CourseContentService.attach`, which also moves the item to the
  assignment's section. A new door calls those two; it does not set
  `assignmentID` itself. `CourseSectionService.moveAssignment` (the
  dashboard move and MCP `set_assignment_course_section`) moves it with its
  assignment in the same transaction, leaving its `sortOrder`.
  `AssignmentDeletion` detaches it into the
  assignment's section at that time, as a detach does. The course clone and
  the bundle export and import carry it. `CourseContentService.update`
  refuses to move an attached item to a section or make it a heading.

### A lecture notebook's setup: `course_content_items.lecture_test_setup_id`

- **Rule:** a setup that a content item names here holds a lecture notebook
  (docs/lecture-notebooks.md). It never gets an `APIAssignment` row and takes
  no submission. So "a setup with no assignment row" no longer always means a
  new-assignment draft: a reader that branches on that asks
  `LectureNotebookService.item(forSetupID:)` first. A student reaches its notebook only while the item is
  published; staff always do. A student's working copy is never rewritten by
  a staff save.
- **Readers:**
  - The notebook page, `/notebook/source`, the student reset and the staff
    save (`WebRoutes+Notebook`, `WebRoutes+NotebookSave`), which switch to
    lecture mode: no Submit, grading mode `none`, no solution.
  - `requireOpenStudentAssignment`, which refuses a `.submission` gate on it
    (`AssignmentSubmissionGateError.lectureNotebook`), so the browser-runner,
    browser-result, upload, GitHub and composite doors all stop there; and
    `studentMayReadAssignmentContent`, which admits a published one (the
    `/api/v1/testsetups/:id/assignment` reads and the vanity link).
  - `gateStudentWrite` (the JupyterLite contents write), which refuses a
    student's write to a lecture copy once the item is hidden.
  - The `/api/v1/browser-runner/*` reads, which treat a setup with no
    assignment as "enrollment only". The lecture's runner zip is empty, so
    they hand out nothing.
  - The admin storage page, whose per-assignment table starts from
    `APIAssignment`, so a lecture's bytes count in the totals and in no row.
  - The student and instructor dashboards, which leave the setup out of the
    assignment rows (it would show as a draft) and give the item its
    Open notebook and Edit notebook actions.
  - `list_content_items`, `get_lecture_notebook` and the content-item outputs
    (`lectureNotebook`).
- **Writers:** `LectureNotebookService` only: `create` (the web
  "Lecture notebook" panel and MCP `create_content_item`), `replaceNotebook`
  and `setLanguage` (MCP `update_content_item`), and `deleteSetup`, which
  `CourseContentService.delete` calls after the item goes. The course clone
  copies the setup (`copySetup`); the bundle export and import carry it as
  `lectureSetupBundleID`. A course purge deletes the setup by course, and the
  foreign key clears the column.

### The reveal moment: `postDeadlineRevealDeadline`

- **Value:** the later of two dates: the effective deadline, and the slip-day
  claim-window ceiling (`slipDayClaimWindowCeiling`).
- **Rule:** this is the one resolver for the reveal moment. Release-tier
  output and the solution reveal both use it (`Sources/APIServer/CLAUDE.md`).
- **One body, two input loaders (#2665):** the pure forms of
  `postDeadlineRevealDeadline` and `solutionVisibleToStudent`
  (`AssignmentDeadlineService.swift`) take loaded inputs: the raw extension
  date and a `SlipDayClaimState`. The database forms load those inputs
  (`slipDayClaimState(for:user:on:)`) and call them. The dashboard's
  `solutionRevealAvailable` passes its batch-loaded values
  (`DashboardSlipDayData.claimState`), so it runs no query for each row.
  `SolutionRevealParityTests` runs the same cases through both callers.
  The result page is a third caller: `studentRevealGates` loads the course,
  the extension and, only when a gate needs it, the slip-day state once, and
  runs both pure bodies on them.
- **Parallel paths:**
  - The slip-day inputs still load in four places: `loadSlipDayDashboardData`,
    the slip-day route, `slipDayClaimState` and `studentRevealGates`.
  - `slipDayOffer` repeats the window arithmetic.
  - A change to what the inputs are must go to all of these.
- **Rule:** a link or a button can hide while its URL still serves the
  content. The opposite must never occur (`docs/solution-visibility.md`,
  "Enforcement chokepoints").

### Release and secret tiers: `releaseVisibilityDeadline`, `SecretRevealState`

- **Policy:** `SlipDayPolicy.releaseRevealHold`, through
  `APICourse.slipDayPolicy`. Also `APIAssignment.secretRevealEnabled`.
- **Readers.** These three gates must agree:
  - The web submission view: `releaseOutputVisible`, then
    `SubmissionResultPresenter`.
  - The JSON results API: `SubmissionQueryRoutes`, through `visibleTiers`.
    Its ETag includes the set of visible tiers.
  - The personal data export: `DataExportContent`.
- **Rules:**
  - The grade includes all tiers, and it does not change at the deadline.
    Only the output is gated.
  - Before the deadline, release rows show by name only.
  - Secret tests show only as totals, unless the student spent a reveal
    token. See the header of `Utilities/TierFilter.swift` and `CLAUDE.md`,
    "Three test tiers".
  - The solution reveal ignores the release-hold opt-out. This is intentional
    (`docs/solution-visibility.md`).

### The solution reveal: `solutionVisibleToStudent`, `requireSolutionVisible`

- **Writers of the policy:**
  - `AssignmentAuthoringService` (web, and MCP `update_assignment`).
  - Bundle import.
- **Readers:**
  - The notebook routes that serve the solution.
  - The notice on the submission page.
  - The dashboard row action, through the same pure form (see "The reveal
    moment").
- **Rule:** the solution shows only when all four conditions are true
  (`docs/solution-visibility.md`, "The reveal gate"):
  1. The policy is `afterDue`.
  2. No deadline override is active.
  3. The assignment is visible to students by its state.
  4. `postDeadlineRevealDeadline` is in the past.
- **Trap:** the three solution routes each had a copy of the guard. One of
  them shipped with no guard. Every route that serves solution content must
  call `requireSolutionVisible`.

### A test's cell pin: `TestSuiteEntry.anchor`

- **Writers:** `SuiteAnchorPinning.apply`
  (`Services/SuiteAnchorPinning.swift`), called by the web
  `PUT /instructor/:id/suite-anchor` route and by MCP `update_suite`.
  `makeWorkerManifestJSON(preserving:)` carries a pin across a suite rewrite.
- **Readers:**
  - `NotebookTestAnchoring` (`Sources/Core/NotebookTestAnchoring.swift`),
    rule 1 of the anchors.
  - The staff suite outline (`InstructorSuiteOutlineBuilder`), the student
    guide (`NotebookGuideBuilder`) and MCP `get_suite`, all through
    `SuiteAnchorResolution` (`Services/SuiteAnchorResolution.swift`). All
    three read the solution, or the template starter before a solution
    exists, so they agree on a test's cell. A change to the rules goes in
    Core; a change to the notebook choice or the reported form goes in
    `SuiteAnchorResolution`.
  - The `RunnerManifest` init removes it, so no runner receives it.
- **Rules** (`docs/notebook-guide.md`, "Pin to a cell"):
  - Only a hand-written entry can be pinned. A generated entry is anchored by
    its family or check.
  - Grading never reads a pin, so a pin alone does not close, re-grade or
    re-validate. An MCP `update_suite` call that sets only pins stays out of
    `finalizeContentEdit`.
  - A caller that saves another edit before the pins checks the pins first
    (`SuiteAnchorPinning.refusal`), so a refused pin cannot leave a changed
    suite that nothing re-validated.

### A guide task's title and header cell: `ck:tasks`

- **Writer:** `placeTasks` in the editor extension
  (`Tools/jupyterlite/chickadee-extension/src/guide.ts`), which `GuideView`
  posts in `ck:tasks` after each redraw as `title` and `cell`.
- **Readers:**
  - The editor's task header (`taskHeader` in `guideView.ts`) and
    `GuideView.taskOf`, which drives `ck:active-cell`.
  - The page outline (`rowLabels` and the row click in
    `Public/notebook-guide.js`).
- **Rules** (`docs/notebook-guide.md`, "Which heading, and the title"):
  - The header and the outline row show the same text. The extension works it
    out (notebook heading, else the section name as written, else the
    server's name); the page only falls back to the last two when no
    extension has sent one.
  - A row click reveals the cell the editor placed the task at (its first
    anchored cell, else its header cell), not a heading or name the notebook
    may lack.
  - An ambiguous anchor does not place a task that has another, and does not
    decide `starter` or "edited since".

### Failure detail: `TestSuiteEntry.failureDetail`

- **Writers:** the suite, family and notebook-check editors, and their MCP
  tools. A family or a check writes its resolved level onto each entry that
  it generates (`docs/failure-detail.md`, "Where it is set").
- **Readers:**
  - `buildFailureDetailByFilename` and `renderOutcomeRow` in
    `SubmissionResultPresenter`. The mask applies after release redaction,
    and only for a viewer who is not staff.
  - `NotebookGuideBuilder`.
  - The JSON results API and the data export, through
    `maskingFailureDetail` (#2662). The API's ETag includes the settings.
- **Rule:** the mask is a display policy. It is not a secret
  (`docs/failure-detail.md`, "Where it is applied"). Every door that shows a
  student their outcomes applies it.

### Grade push: `requestGradePush`

- **Callers:**
  - `ResultIngestEffects`.
  - `GradeOverrides`.
  - The class-goal freeze in `AchievementEvaluationService`.
- **Rules:**
  - A new trigger calls `requestGradePush` one time. The function sends to
    BrightSpace and to LTI AGS.
  - `course.usesLTIGrades` makes the two integrations exclusive.
  - `GradePushCoverageTests` keeps the calls for each integration inside
    `GradePushRequest.swift`.
- **Trap:** the browser result path once did not set the BrightSpace flag. As
  a result, notebook labs did not reach LEARN (`GradePushRequest.swift`
  header).
- **Edge case:** an assignment with no due date never freezes its class goal.
  Its bonus reaches LEARN only through "Push all"
  (`docs/brightspace-setup.md`, "What triggers a push").

### A lab's item coverage: `group_class_item_coverage`

- **Writers** (`recordLabItemCoverage`; `docs/lab-groups.md`, slice 5b):
  `recordClassItemCoverage` for the lab of the session at submission, a
  lab's composite tile (`CompositeContributions.cover`) and a lab's spare
  (`CompositeSpares.record`).
- **Readers:** the class-goal sweep (`labItemCoverage`).
- **Rules:**
  - The first finder in a lab keeps an item. Coverage never retreats: no
    foreign key to the user, and Remove keeps it.
  - On an activity that runs per lab group, no writer writes
    `class_item_coverage`. A new writer of item coverage branches on the
    lab the same way.
  - The whole class's `class_item_coverage` has three readers: the sweep's
    whole-class branch, the instructor's coverage section
    (`buildAssignmentCoverageRows`), and a bug hunt's board
    (`BugHuntCoverage.read`, `docs/bug-hunt-code-map.md`). The coverage
    section treats no rows as "not a contribution assignment", so it is
    empty on a per-group activity; it has no lab reader yet. A bug hunt
    cannot run per lab group, so its board reads the whole class only.
  - A bug hunt's board looks items up by the runner's outcome name of each
    listed script (`runnerOutcomeTestName`). Renaming a listed entry's
    display name after the class has covered it leaves the old row under
    the old name, and the board reads that item as uncovered.
  - A bug hunt's `items` name suite scripts, and only `set_activity` checks
    them (`ActivityAuthoring.validateBugHunt`). A suite edit that removes or
    renames a listed script leaves an item that no result can cover, so the
    board stops short of 100%. Call `set_activity` with the new list after
    such an edit.
  - Only a contribution assignment writes these rows (a starter with slot
    cells). A bug hunt whose starter has none saves, and its board says so
    (`BugHuntPresentation.recordsCoverage`).
  - Turning `runsPerGroup` off leaves the lab coverage unread: the item
    goal counts from `class_item_coverage` again.
  - Course delete removes it (`LabGoalGroups.deleteClassGoalData`).

### A class corpus run: `class_coverage_runs`

- **Writers:** `scheduleClassCorpusRun`, from the result ingest
  (`afterSubmission:`), and `recordClassCoverageRun` for the run's result.
- **Readers:** the class-goal sweep (`latestClassCoverageRun`) and the
  debounce in `scheduleClassCorpusRun`.
- **Rules** (`docs/lab-groups.md`, slice 5c):
  - `group_id` names a lab's run; nil is the whole class's. Every reader
    filters on it, so a whole-class read never sees a lab's run.
  - A lab's corpus is the lab's students (`LabGoalGroups`), the same
    people the goal's breadth counts. Remove takes a student out of the
    lab's next run; item coverage keeps their items.

### The class-goal bonus: `classGoalBonusPoints`

- **Writers:** the sweep (`evaluateClassGoalAchievements`) writes
  `achievement_results`. For an activity that runs per lab group it writes
  `group_achievement_results` instead, one set per lab
  (`writeLabGoalSnapshots`; `docs/lab-groups.md`, slice 5a).
- **Readers:** the result page (`applyClassGoalBonus`,
  `LabGoalGroups.snapshots` and `classGoalViews`), the LEARN push (`bestGradeForStudent`) and the
  grades CSV (`ClassGoalBonusTable`).
- **Rules:**
  - The bonus belongs to a student: pass the student. On a per-group
    activity it is the student's lab's (`LabGoalGroups`), and a student in
    no lab earns none.
  - A new grade-of-record site reads the bonus through
    `classGoalBonusPoints` or `ClassGoalBonusTable`, never a snapshot table.
  - A new reader of a student's lab for a goal uses `LabGoalGroups`
    (`byStudent`, or `lab(of:)` for one student), so the sweep and the bonus
    agree. `LeaderboardGroupScope.studentGroup`, which picks the board a
    student sees, is the one parallel reader: it reads the same join first,
    then a group the student ranked in, and ranking needs a join.

### The award ledger and course achievements: `achievement_awards`, `courses.achievements`

- **Writers:**
  - `AchievementAwardStore.record` (assignment badges) and
    `grantCourseAchievements` (course achievements), from the student's own
    pages: the result page and the dashboard store assignment badges, and
    the result page and the account page grant course achievements. The one
    staff writer is Recompute on the course Achievements tab
    (`POST /instructor/achievements/recompute`, TA and above), which grants
    course achievements for every enrolled student and stores no assignment
    badge.
  - `AchievementsEditing.apply(rows:course:on:)` writes
    `courses.achievements`. Its callers are the course Achievements tab
    (`PUT /instructor/achievements/rows`) and MCP `update_course_achievements`,
    both TA and above in a course that is not archived.
  - Course deletion (`deleteAwards`, `deleteCourseAwards`) and assignment
    deletion remove ledger rows.
- **Readers:** the course evaluator (`courseProgress`, which reads the
  assignment-level rows for `achievementsEarned`), the account export, and
  "Earned so far" on the course Achievements tab, which shows course staff
  the names of the students who hold each course award (web only, never
  MCP).
- **Rules:**
  - A ledger row is written off the grading path and is never taken back by
    a regrade (`docs/achievement-rewards.md`, decision 2). A staff view
    writes nothing, except Recompute.
  - Recompute stores no assignment badge, so an `achievementsEarned`
    condition counts only the badges the student's own pages stored. A
    badge waits for the student's next result page or dashboard load.
  - A course signal counts only assignments that
    `assignmentVisibleToStudentByState` admits. A new visibility state must
    keep that true for the course counts as for the dashboard.
  - `achievementsEarned` reads the ledger, so the result page stores the
    assignment badges before it grants the course achievements.
  - A signal's level (`AchievementSignal.allowedLevels`) decides where it may
    be saved. The editor and the validator both derive from it.
  - A course achievement's id is its identity in the ledger. A writer keeps
    each existing row's id: a row saved without one gets a new id, and the
    students who earned the old one earn it again as a second award.
  - No MCP tool reads the ledger (`MCPStudentDataWallTests`, and no grant in
    `deploy/sql/mcp-least-privilege-role.sql`).

---

## The grading pipeline

### A manifest suite row: `TestSuiteEntry`

- **Writers:**
  - The `applySuiteEdit` chokepoint (`Services/SuiteEditing.swift`). All web
    and MCP suite edits go through it.
  - `applyPatternFamilies`. The new-assignment route and
    `GlobalInputsService` also call it directly.
  - `SuiteEntryBuilder`.
  - `makeWorkerManifestJSON(preserving:)`.
  - A version restore.
  - The cell pin only (`anchor`): `SuiteAnchorPinning`, below.
- **Readers:**
  - The native suite mapping
    (`Sources/Worker/RunnerDaemon+SuiteExecution.swift`).
  - The browser suite mapping (`Public/browser-runner.js`).
  - `languagesRequiredToGrade`.
  - `suiteTimeBudget` in the stuck-submission reaper.
- **Rules:**
  - The encoder writes only values that are not the default. It writes
    `points` when the value is not 1. A missing key decodes to 1, so a
    0-point gate would start to count toward the score
    (`Sources/Core/TestProperties.swift`).
  - An entry sets `generatedBy` or `generatedByCheck`, never both.
  - A raw script edit refuses a generated entry.
  - A manifest rewrite copies the decoded manifest. A new dictionary loses
    fields (`Sources/APIServer/CLAUDE.md`; `docs/language-declaration.md`,
    "An adjacent defect").
- **Parallel paths:**
  - The map from an entry to a `SuiteItem` is in Swift and in JS.
  - The default time limit, 10 seconds, is written in five places:
    `Public/browser-runner.js`, `GetSuiteTool`, `InstructorDashboardRoutes`,
    the default parameter of `makeWorkerManifestJSON`, and a JSON literal in
    `AssignmentAuthoringService`.

### Time limits: `timeLimitSeconds`

- **Rule:** use the entry value. If it is not set, use the manifest value.
- **Readers.** Each of these applies the rule itself:
  - The native worker.
  - The browser runner.
  - The stuck-submission reaper.
- RunnerCore `executeSuites` does not apply the rule. A change to the rule
  must go to all three readers.
- **Family rule:** `PatternCase.resolvedTimeLimit` uses the case value, then
  the family default, then nil.

### Dependencies, points and score

- **Rules:**
  - A `family:<id>` token in `dependsOn` expands to the family's generated
    filenames before the manifest is saved. The saved manifest never contains
    the token (`PatternFamilyApplication`).
  - When the RunnerCore dependency gate skips a test, the test gets score 0.
    It keeps its points, and it counts in `totalPoints`.
  - `score` is credit, clamped to 0...1. `metric` is not clamped, and it is
    never credit (`CLAUDE.md`, "Test Script Contract").
  - `Tests/Fixtures/output-contract.json` pins how output is interpreted, for
    the native build and for the vendored wasm. After a RunnerCore change,
    vendor the wasm again. If you do not, the browser grader runs the old
    code.
- **Trap:** the old manifest's dependencies were once carried forward. This
  made family dependencies "sticky", with references to deleted files that no
  edit could remove.

### A Python submission's own exit: `_check_submission_exit`

- **Writer:** `_check_submission_exit` in `Tools/runner-support/test_runtime.py`.
  A `SystemExit` raised in a student file becomes an error (`SystemExit(2)`).
- **Callers:** the native bootstrap (`Sources/Worker/ScriptInvocation.swift`)
  and the browser grading cell (`runScriptCellPython` in
  `Public/python-grading-shared.js`).
- **Readers:** notebook checks that call `student_main_state`, whose exit
  reaches the test script. The `programIO` family catches the student's exit
  itself, so the check never sees it.
- **Rules:**
  - Both graders call this one function, so they cannot disagree about which
    exits count. Change the rule there, not in either caller.
  - The browser cell skips the check when the loaded helper lacks it, so it is
    only as strict as the helper it loads.
- **Parallel paths:** the R, Lua, Octave and Racket runtimes each carry their
  own exit check, with no shared function. A change to the rule for one
  language does not reach the others.

### Does a pattern kind call a function: `PatternKind.callsFunction`

- **Writer:** only the exhaustive switch in
  `Sources/Core/Models/PatternFamily.swift`. It has no `default:` arm (#2714).
- **Readers:**
  - The identifier check on `functionName` and the reserved existence-guard
    case key (`PatternFamilyValidator`).
  - The existence guard and the generated filename list
    (`PatternFamilyRenderer`).
  - The notebook anchor (`NotebookTestAnchoring.familyTarget`).
- **Rule:** the validator, the existence guard and the anchor must agree on
  which kinds call a function. All three read this one value.
  `PatternKindCallsFunctionTests` pins the answer for each kind.
- **Parallel path:** `Public/pattern-family-editor.js` names
  `variable_equality` and `program_io` for its case and stdin columns. It does
  not read `callsFunction`. A new kind that calls no function must also go
  there.

### Compiled output that grading execs: `LanguageDescriptor.executableOutputProbe`

- **Writer:** the language literals in `Sources/Core/LanguageDescriptor.swift`.
  Only C++ sets a probe.
- **Readers:**
  - `capabilityRequiresExecutableOutput`, which is derived from it.
  - The runner exec probe (`Sources/Worker/RunnerProfileDetector.swift`). A
    runner that cannot compile and run the probe does not advertise the
    language.
  - The compiled-solution shape in `Utilities/TestScriptTemplates.swift`.
- **Rule:** a language that needs executable output always has a probe
  program, so the runner never advertises an unchecked capability
  (`ExecutableOutputProbeTests`, #2714).

### The declared language and `languagesRequiredToGrade`

- **Writers:**
  - Only `applyLanguageDeclaration`, through `changeDeclaredLanguage`. Its
    callers are the save-edit route and MCP `set_assignment_language`.
  - `derivedDeclaration` runs only at two boundaries: test setup upload and
    bundle import.
- **Readers of the union:** `RunnerLanguageGate.evaluate`, through
  `claimCompatibility`. The claim walk and `UnclaimableJobsRule` share it, so
  the alert and the claim agree.
- **Rules:**
  - Nothing infers a language.
  - No `language:` parameter has a default (`docs/language-declaration.md`).
  - The runner advertises `AssignmentLanguage.capabilityName`, and the gate
    compares the same name. Both sides must use it.
- **Parallel paths.** Four places map a file extension to a language:
  - `LanguageDescriptor.scriptExtensions`, through
    `languageByScriptExtension`.
  - RunnerCore `classifyScriptInterpreter`.
  - The generated `INTERPRETER_KINDS` table in `Public/browser-runner.js`.
  - The zip scan in `AssignmentRequirementHelpers`, which uses the first one.
  - A new language or extension must go to all of them
    (`docs/adding-a-xeus-kernel.md`).
- **Edge case:** a version restore can change the language without
  `changeDeclaredLanguage`. The restore writes the snapshot manifest as it was
  stored.

### The notebook header, notebook parsing and cell source

- **Readers:**
  - `NotebookHeader` (`Sources/Core/NotebookHeader.swift`), a typed decode of
    the header only. Its callers are `derivedDeclaration`, the
    notebook-functions scan route, `submissionNotebookLanguage`
    (`Sources/Worker/SubmissionStaging.swift`) and
    `inferredRawSubmissionExtension`.
  - The worker's `NotebookExtractor` and `SubmissionValidation.validatedNotebook`
    (`Sources/Worker/SubmissionPolicy.swift`) parse the whole notebook with
    `JSONValue.object(from:)` and read the kernel names through
    `NotebookHeader.Metadata(_:)`.
  - `NotebookCellView` (`Sources/Core/NotebookCellView.swift`), a typed
    decode of each cell's type, source, id and tags that skips the outputs.
    Its callers are read-only: `ReflectionCells`, the definition and function
    scans, `SolutionNotebookExtractor` and the notebook guide's starter
    sources. The guide indexes the cells by the indices that the definition
    scan computes, so both must read the same cell list.
  - The notebook rewriters (`normalizeNotebookForJupyterLite`,
    `mergeNotebook`, `filterNotebook`, `NotebookSubstitution.apply`,
    `PersonalizedCellRestoration`, the class corpus) parse with
    `JSONValue.object(from:)` and write with `JSONValue.data(fromObject:)`,
    which sorts keys. The saves store their output, and assignment
    versioning hashes it, so it must stay deterministic: a rewriter must not
    encode any other way. The read-time uses (`filterNotebook` and
    `normalizeNotebookForJupyterLite` on page open, `NotebookSubstitution`
    for working copies) are not hashed.
  - `sameNotebookContent` compares decoded `JSONValue` objects, so key order
    does not count, but an `Int` and a `Double` of the same value do: `1` and
    `1.0` compare unequal, and that means one refresh of a staff copy.
  - The server's validity gates (`notebookCellCount` on the notebook save,
    the starter and solution checks in `PublishedAssignmentRoutes+SaveEdit`
    and `TestSetupRoutes`) use `JSONSerialization`, on purpose: they keep
    nothing from the parse.
- **Rules:**
  - `NotebookHeader` and `NotebookCellView` are reads, not validity checks.
    They do not check the parts that they skip. A validity gate decodes
    every value: the worker with `JSONValue.object(from:)`, the server with
    `JSONSerialization`.
  - A field of the wrong type reads as absent. Only input that is not a JSON
    object fails the read.
  - `fromNotebookMetadata` has one overload, and it calls
    `languageFromKernelNames`, the one sniff.
- **Parallel paths:**
  - Two parsers. `JSONDecoder` (`NotebookHeader`, `NotebookCellView`,
    `JSONValue.object(from:)`) and `JSONSerialization` differ on UTF-32
    input with a byte-order mark and on duplicate keys (the first value wins
    in `JSONDecoder`, the last in `JSONSerialization`). So a server validity
    gate can accept a notebook that the rest of the code reads differently. `NotebookHeaderTests`, `NotebookCellViewTests` and
    `JSONValueAccessorsTests` pin the differences.
  - Two readers of a cell's source: `NotebookCellSources.cellSource` (over
    `[String: JSONValue]`) and `NotebookCellView.source`. An array source
    counts only when every element is a string. A change to one must go to
    the other.

### A stored starter notebook holds no outputs: `NotebookOutputs`

- **Invariant:** the starter notebook stored for a setup has no cell outputs,
  execution counts or execution timing, so students run each cell themselves.
  The author's own working copy and the solution notebook keep theirs.
- **Writers:** every starter write clears them. `starterNotebookForStorage`
  normalizes and clears; it is called by
  `AssignmentAuthoringService.writeAssignmentNotebook` (the editor save, MCP
  `update_notebook` and `create_assignment`), the new-assignment save, Save &
  Validate (`persistAssignmentNotebook`), the draft upload, and both
  `TestSetupRoutes` writes. Course bundle import and version restore call
  `NotebookOutputs.stripped` directly. A starter read from the setup zip is
  cleared in `resolveNotebook`. `StripStarterNotebookOutputs` (since deleted) cleaned
  the files stored before this. A new starter write site must clear them too.
- **Comparisons that must agree:** `sameDraftContent` (the server-drive draft
  sync) clears each cell with `NotebookOutputs.clearingRunState`, and the
  `refreshFromSeed` path of `ensureUserNotebookWorkingCopy` compares both sides
  after `NotebookOutputs.stripped`. If either compared outputs, every save
  would make the author's copy look stale and rewrite it under the open editor.
- **Versioning:** the migration rewrites files without recording a version, and
  a restore of a snapshot taken with outputs stores the cleared bytes. So
  restoring that snapshot a second time is not `alreadyCurrent`; it records
  another version.

### Grading and submission mode: `effectiveGradingMode`, `effectiveSubmissionMode`

- **Rule:** every consumer reads the effective value, not the raw field. Only
  coherence and authoring code read the raw field.
- **Fact:** the claim walk also takes pending submissions in browser mode. So
  the native worker grades a retest or a failover of a browser-graded
  submission. For this reason, the two graders must agree, and the language
  gate also covers browser assignments.
- **Consumer:** `BrowserRunnerRoutes.requireBrowserRunnerAccess` reads the
  effective mode for the browser-runner download, manifest and seed (#2763).
  A caller who is not course staff gets 403 unless the mode is `browser`, or
  when the manifest does not decode. Staff pass, so the notebook preview,
  instructor validation and the Present-page arena still work.
- **Parallel path that differs on purpose:** on a manifest that does not
  decode, `decodeManifestGradingMode` seeds the notebook page with `browser`,
  but `requireBrowserRunnerAccess` refuses a student. The runner then fails
  with a visible error and fails over to the worker. Nothing leaks.

### The declared assignment type: `assignments.assignment_type`

- **Rule:** the type is declared, never inferred from a title.
  `AssignmentType.derivedDeclaration` (effective grading mode, then the
  `activity` block) runs only where a row is created (and ran once in the
  since-deleted `BackfillAssignmentType`), and each records the result at once
  (docs/assignment-types.md).
- **Rules the type carries** (phase 2): an Assignment refuses browser grading
  (read as the effective mode), and a Class activity needs an `activity`
  block. Both live in `ManifestCoherence.typeViolations`, so every door that
  checks the manifest rules checks them, and an edit is refused only for a
  rule it introduces (`violation(for:introducedBy:in:)`), never for one the
  row inherits. A row that stores no type (`declaredAssignmentType` nil, test
  fixtures only) gets no type rule.
- **Writers of the type:** every creator through
  `NewAssignmentFields.assignmentType` (no default): the new-assignment page
  (its Type select, which starts on the "+ Add" menu's `?type=`, else
  Assignment), MCP
  `create_assignment` (its `assignmentType`, else the derivation), quick
  publish (the derivation). The clone and the bundle import carry the type
  through `admissibleAssignmentType`, which turns a browser-graded Assignment
  into a Lab and copies anything else as it is. A change of type goes through
  `AssignmentTypeChange.apply` (the edit page's Type select and MCP
  `update_assignment`): it checks `ManifestCoherence.violation(declaring:over:in:)`
  and writes an `assignment.type_changed` audit record.
- **Writers that must check the type:** every writer of the grading mode, the
  submission mode, the language or the activity: `setManifestGradingMode`,
  `setManifestSubmissionMode`, `changeDeclaredLanguage`,
  `ActivityAuthoring.setActivity` (each reads `declaredAssignmentType(of:)`),
  MCP `set_grading_mode`, `set_submission_mode` and
  `restore_assignment_version`. A new writer of one of those fields passes
  the type to `ManifestCoherence`; nil is right only where no assignment row
  exists yet (the zip upload) or the edit cannot change a type rule (a
  dataset edit).
- **Readers:** the row tile on the instructor dashboard, the student course
  page and the admin course page (`AssignmentTypeTile`), MCP `get_assignment`,
  `check_assignment` (the type rules are `manifest.incoherent` findings), the
  bundle export, the BrightSpace sweep and the frozen class-goal requeue
  (`APIAssignment.isExcludedFromGradePush`), the LTI AGS sweep, the
  BrightSpace result flag (`flagResultForBrightSpaceSync`) and the BrightSpace
  grade-clear sweep (`AssignmentType.pushesGradesToLMS`), and the slip-day offer, the claim
  state and the dashboard's slip-day action (`AssignmentType.allowsSlipDays`).
- **Parallel path that differs on purpose:** the LTI sweep reads only the type,
  because it never read the BrightSpace "Do not sync" flag.
- **Known gap:** the BrightSpace page (`BrightSpacePagePresenter`) still shows a
  Class activity's mapped grade item rather than "Do not sync", and "Push all"
  can still queue its rows, which the sweeps then drop without sending.
- **Fact:** a section has no grading mode and no type. A section move changes
  neither the type nor the grading mode.

### A new item's type: the "+ Add" menu's `?type=`

- **Rule:** a section never chooses a type. The Overview's "+ Add" menu links
  each graded type to `/instructor/new?type=…`; the create page's Type select
  starts there, else on Assignment (`newAssignmentDeclaredType`).
- **Writers:** `AssignmentsPage` (`AddItemMenu`).
- **Readers:** `newAssignmentPage` (`DraftAssignmentRoutes+NewAssignment`).
- **Fact:** `course_sections` has no type or grading-mode column. The dead
  `default_assignment_type` and `default_grading_mode` columns are dropped
  in 0.6.0 (`DropSectionDefaultColumns`).

### What a runner receives: `RunnerManifest` and the cache key

- **Rules:**
  - `RunnerManifest` removes these fields: families, checks, `=` expressions,
    datasets, grader-only files, the activity, `minimumRunnerVersion` and the
    anchor. A new `TestProperties` field reaches a runner only when you add
    it to `RunnerManifest`.
  - The test setup cache key (`testSetupCacheKey`) is the setup ID, plus a
    hash of the download URL and the stable-encoded runner manifest. The URL
    carries the download version. Thus any suite edit makes a new cache entry
    (`Sources/Worker/CLAUDE.md`).
  - Use `ManifestCodec.stableEncoder`, not `.encoder` (#1526).
  - No student identity goes into the key or into the cached directory.
    Per-student bytes go only into the scratch copy for each job
    (`docs/datasets.md`, "Runner cache is preserved").
  - The runner evicts a cache entry by renaming it to a
    `<key>-<uuid>.tmp` tombstone in the hidden `.evicted/` directory under
    the cache root, on the cache actor, then deleting the tombstone off the
    actor. The delete never removes a child of the cache root itself: on
    Linux, `contentsOfDirectory(at:includingPropertiesForKeys:options:)`
    throws when a child is deleted during the read. The restart scan skips
    `.evicted/` (it has no `prepared`), and startup removes it and any
    leftover tombstone. A population of the same key never touches a
    tombstone.
  - The cache root is the runner's work root in production, so `.evicted/`
    is a permanent child of it, beside the job workspaces and scratch copies.
    Code that walks or sweeps the work root must not count `.evicted/` as an
    entry or a job directory, and must not remove it while the runner runs.
  - A scratch copy that loses the race with eviction is retried once. On
    Linux the copy throws `.fileReadNoSuchFile` when the entry is gone
    before the copy starts and `.fileNoSuchFile` when it goes during the
    copy, so `isEvictionRace` accepts both. A failed copy removes its
    partial `chickadee_ts_` directory.

### Process-wide caches of setup content

Three caches answer repeated reads of a setup's manifest, scripts and
notebook. Each is per process, so the blue-green processes need no
coordination, and each must see every edit.

- **`ManifestDecodeMemo`** (`Utilities/ManifestDecodeMemo.swift`), behind
  `decodeManifest(from:)` and `APITestSetup.decodedManifest()`.
  - **Key:** the exact `test_setups.manifest` bytes, so an edit by any
    process misses and nothing is invalidated.
  - **Rules:** keep it keyed on the bytes, never on a setup ID. A failed
    decode is never memoized. `TestProperties` is a value type, so a caller
    that changes its copy changes nothing the memo returns. The claim walk's
    strict validation decode does not use the memo, so its error still
    surfaces.
- **`ZipScriptTextCache`** (`Services/ZipScriptTextCache.swift`).
  - **Readers:** the notebook guide (`guideInputs`), the suite outline, the
    suite editor and MCP `get_suite`.
  - **Key:** the zip path, checked against its mtime, its size and a digest
    of its central directory, which holds every entry's CRC.
  - **Rules:** every zip mutation replaces the file (`replaceSetupZip`), so
    the digest changes. Scripts are read with `unzip -p` only, never
    extracted to disk, so a symlink entry still returns its link text. A
    ZIP64 archive or a damaged end record is read uncached. A failed
    extraction is never remembered.
- **`NotebookBytesCache`** (`Services/NotebookBytesCache.swift`).
  - **Holds:** found notebooks, setups remembered as having no notebook,
    and each cached notebook's contribution slot count
    (`declaredContributionSlotCount`), which result ingest reads.
  - **Rules:** a setup is remembered as absent only when the zip is the
    backing file and it lists entries with no notebook candidate. The entry
    is keyed on the zip's mtime and size plus `starterNotebook`, the same
    validators a found notebook uses. A flat notebook file, an empty or
    failed listing, or a failed extraction is never remembered.

### The claim walk: `ClaimCandidateLoader`, `ClaimCandidateGroup`

- **Order:** `ClaimCandidateGroup.allCases` is the claim priority: fresh
  student work, retests, tournament matches, solution runs, starter runs,
  composite spares, the class corpus run, composite references.
- **Rules:**
  - `WorkerJobClaim.claimNextEligibleJob` loads one group at a time and
    stops at the first claim. `collectClaimCandidates` is the eager form for
    callers that need the whole order.
  - Fresh and retest student work share one 50-row scan cap: retests fill
    what fresh work leaves. Fresh work is read in two pages: the first 10,
    then the rest only when none of the 10 can be claimed
    (`ClaimCandidateGroup.freshStudentRest`, keyset from the last row's
    time). A change to the fresh pass's order or filter must change both
    pages.
  - The validation groups throw on a missing setup or an undecodable
    manifest. The other groups skip the candidate.
  - A new submission kind that a runner grades needs a group here, or no
    runner ever claims it.
  - `ClaimWalk` reads each assignment's requirements and compatibility once
    per poll, and emits one "no compatible runner" diagnostic after every
    group is walked.
- **Index coupling.** The candidate queries and the idle-poll probe depend
  on named indexes, so the loader and the migrations move together:
  - The fresh pass sorts on `retested_at` before `submitted_at`, and the
    idle probe in `WorkerJobClaim` sorts on `kind`. Neither sort changes a
    result; each keeps the planner on a status-led index
    (`idx_submissions_claim_priority`, `idx_submissions_status_kind_submitted_at`)
    whatever the statistics say. Do not remove them as a cleanup.
  - The retest pass reads the partial index
    `idx_submissions_pending_retest_submitted_at`, whose predicate is the
    query's whole filter (`CreatePendingRetestIndex`). A change to the
    status, kind or `retested_at` filter of that pass must change the
    predicate too.
  - A wrong plan here changes no result, only the time: a full walk of
    `submissions` on every poll. Check a new candidate query with
    `EXPLAIN` under statistics taken during a backlog.

### A submission's claim and the result it takes: `worker_id`, `assigned_at`, `ResultClaimCheck`

- **Writers:** the claim statement (`WorkerJobClaim.claimSubmission`) sets
  `status = assigned`, `worker_id` and `assigned_at`. Three paths re-queue a
  row and clear both: a forced retest
  (`bulkFlipStudentSubmissionsToPending(force: true)`), the stuck-submission
  reaper (`reapStuckAssignedSubmissions`) and the claim's own decode-failure
  rollback.
- **Readers:** result ingest (`ResultRoutes.reportResults`) accepts a report
  only when `ResultClaimCheck.lockCurrentClaim` finds the row `assigned` to
  the reporting runner (the signed `X-Worker-Id`), or `complete` under its
  claim (a replay), and, when the report echoes `claimToken`, only for the
  claim whose `assigned_at` that token names (`WorkerClaimToken`). A report
  with no `X-Worker-Id` is checked by its token alone. Anything else is HTTP
  410, and the runner drops the job (`ReporterError.claimSuperseded`).
- **Rules:**
  - A new path that re-queues an `assigned` row must clear `worker_id` and
    `assigned_at`, or the old claim's report still completes it.
  - A new path that posts a worker result must claim the row first. Tests
    that seed a row directly call `markClaimedForResultReport`. The
    visual-regression seed (`Tools/visual-regression/seed.mjs`) claims each
    row in its scratch database with `assigned_at = submitted_at` and posts
    the token with no runner id, so the `/admin` baseline shows no runner
    and a fixed queue wait.
  - A replay that passes the gate runs the whole ingest again: a second
    result row and the effects again, as before the gate (a replayed
    tournament report finishes an advance that failed, #2184).
  - The browser result (`BrowserResultRoutes`) is not gated: it creates its
    own `complete` row in the same request, so no claim can go stale.
- **Trap:** a forced "Retest all" re-queued rows mid-grade, and the old
  claim's report completed the row with the old suite's grade, so the retest
  never ran, or added a second result beside the retest's own.

### Held runner polls: `PendingWorkSignal`, `WorkerLongPoll`

- **Writers:** `SubmissionIntake.accept` calls `notify()` once a `pending`
  student row is committed. The signal's own watcher calls it when
  `WorkerJobClaim.pendingCount` rises, once a second while a poll is held.
  `PendingWorkSignalLifecycleHandler` closes it at shutdown.
- **Readers:** `WorkerJobRoutes.requestJob`, for a poll whose
  `WorkerActivityPayload.longPollSeconds` asks for a hold. The runner's
  `JobPoller.pollForJob` reads the `WorkerLongPoll.heldHeader` on the 204.
- **Rules:**
  - Call `notify()` after the row is committed, not inside the transaction
    that writes it. A poll woken before the commit cannot see the row, and
    goes back to waiting until the watcher counts it.
  - Call it after the row's other effects too. A woken poll claims the row
    at once, and the claim's `recordJobAssigned` writes the same
    `JobExecutionMetric` and `APISubmissionDiagnostics` rows that
    `recordSubmissionCreated` writes; neither write takes a lock, so the two
    must not overlap.
  - Every other path that makes a row pending (validation runs, retests, the
    stuck-claim reaper, a second server process during a cutover) relies on
    the watcher. Its pickup usually takes up to a second, and at worst the
    rest of the hold: the watcher misses a row that arrives between a poll's
    last claim and its first count, or in the same second that another row
    is claimed. A path a student waits on calls `notify()` too.
  - A held poll walks the claim again on every wake, but reports a job no
    compatible runner can take only on its first walk
    (`reportsNoCompatibleRunner`), so the blocked-job count stays a count of
    jobs, not of wakes.
  - The time a held poll waits (`Request.heldPollWait`) is left out of its
    request timing, so the hot-path stats and `request_metrics` still
    measure the server's work.
  - The watcher wakes polls only when the count rises. A pending row that no
    runner can claim must not wake the held polls on every count.
  - The hold stays below the runner's 30 s request timeout
    (`WorkerLongPoll.maxHoldSeconds`). The close runs before Vapor waits for
    in-flight requests, so a deploy's drain does not wait for a held poll.
  - Each side falls back alone: a poll without `longPollSeconds` is
    answered at once, and a runner that gets a 204 without the header backs
    off as before.

### Pending queue depth: `pendingQueueDepth`, `queueDepthForLog`

- **Writer:** `OperationalDiagnosticsService` counts pending rows
  (`countPendingQueueDepth`).
- **Readers:**
  - `pendingQueueDepth(on:)`: exact on every call. MCP `get_queue_state`
    reads it.
  - `queueDepthForLog(on:logger:)`: the `queue_depth` field of the
    `job_enqueued` and `job_assigned` log lines. It skips the count when the
    logger is above `info`, and above 1,000 pending rows it reuses a count up
    to 5 seconds old (`QueueDepthLogSampleStore`).
  - The backed-up-queue health rule counts on its own
    (`ServerHealthAlertService.loadPendingQueueState`).
- **Rule:** only those two log lines may read `queueDepthForLog`. An alert, a
  page, an MCP tool or any decision reads the exact count.

### A health alert's summary and details: `RuleEvaluation`

- **Writers:** each rule's `decide…` function in `ServerHealthAlertService`,
  `RunnerMissingRule`, `UnclaimableJobsRule`, `DeployerHealthRule`,
  `DiskSpaceRule`, the two course-link rules and `CollationVersionMismatchRule`.
  They read runner IDs from `WorkerActivityStore`, assignment titles from
  `APIAssignment` and `brightspace_sync_log`, the deploy daemon's
  `status.json`, and the collation versions in `pg_database`.
- **Readers:** the webhook (`AlertSender.text` wraps the summary), the
  `/admin/alerts` recent-firings list, and MCP `get_health_alerts`. All three
  pass the summary through as text. The cooldown keys on the rule and
  `isFiring`, never on the summary text.
- **Rule:** a summary names what it is about, gives a time in minutes or
  hours (a state rule with no duration, such as a collation mismatch, gives
  none), and says where to look. A list of names goes through
  `alertNamedList` (`Utilities/AlertText.swift`), which stops at five; the
  full list goes in `details`. Names are runner IDs and assignment titles,
  which staff chose; no student's name or data goes in an alert.

### The per-student seed, inputs and datasets

- **Seeds:**
  - `AssignmentSeedStore.ensureSeed`. Do not call it inside a transaction.
  - `CourseSeedStore`.
  - `DatasetSeedDerivation.effectiveSeed`.
- **Parallel paths.** These must give the same values:
  - The worker job payload (`WorkerJobRoutes.buildJobPayload`).
  - The browser seed endpoint (`BrowserRunnerRoutes.getAssignmentSeed`). It
    answers a student only for a browser-graded setup (#2763).
  - Both use `gradingInputs`, `CompositeSlots` and `DatasetResolver.resolve`.
- **Parallel paths.** The student's download must give the same bytes as
  grading:
  - `StudentDatasetDelivery`.
  - `NotebookWorkingCopyStore`.
  - `PersonalizationSubstitution`.
- **Rules:**
  - An expression reads the student's slice, not the pool.
  - The server resolves the bytes one time. Nothing samples them again
    (`docs/datasets.md`).
  - `variesPerStudent` is not a wider `hasPersonalization`. Each predicate
    has its own readers. Do not use one in place of the other.
  - Whether a dataset is the same for every student is
    `DatasetDeliveryMode.init`, and nothing else states it. Its modes are
    `shared`, `perPart` and `perStudent`. Four features read it: the working-copy writer (`writeDatasetFiles`), `isShared` (the
    ranked activities), the Files panel note (`DatasetDeliveryNote`) and MCP
    `datasetDelivery`. A `shared` dataset is a link to the shared extraction
    in the working copy; a `perStudent` one is a real file
    (`docs/dataset-shared-delivery.md`).
  - A library attachment's sample that covers its whole file is not stored:
    `applyDatasetsEdit` (the web and `set_dataset`) and the library attach
    pass it through `DatasetWholeFileNormalization.swift`, which drops the
    sample and keeps the spec. The mode therefore turns `shared`, so the
    working-copy writer links the file and a ranked activity (`isShared`)
    accepts it. The coherence check runs on the normalized specs. A plain
    file's spec is never dropped by this: `StudentDatasetDelivery` and the
    submit page's dataset links (`SubmitDatasetLink`) read "a spec exists",
    and an upload-only student receives the file only through them. The
    update to another version keeps its sample. Any new door that saves a
    library spec must call `normalizedForSave`. `WholeFileSampleCheck` and
    the MCP warnings use the same rule (`DatasetWholeFileSample.deliversWholeFile`).
  - A write never goes through a dataset link:
    `DatasetWorkingCopyPlacement.write` removes the link first. A change of
    mode is reconciled on the next visit by `datasetTargetIsCurrent`, which
    asks for each target's form, not only its presence.
  - A partition's parts are stored once per fingerprint under
    `{testSetupsDirectory}dataset-parts/<setupID>/` (`DatasetPartStore`), and
    each student's working copy links to their part. Three features meet
    there: the working-copy writer publishes and sweeps it, the links of
    every student in the assignment read it, and `DiskUsage` counts it with
    the setup. Rules: a published fingerprint directory is never written
    again; the bytes come from `DatasetMaterializer.allParts`, pinned to what
    grading materializes; a sweep keeps every current fingerprint and removes
    a superseded one a day after it first marks it. The part a student is
    dealt is `DatasetSpec.part(forDeal:)` for the materializer, the stored
    part names and `DatasetLinkTargets` alike, so a change to that rule moves
    all three. Where a student's copy belongs is
    `DatasetLinkTargets.placement`, which both the writer and the skip check
    read.

### Dataset format: `DatasetFormat`

- **Objects:** `DatasetSpec.format` (`csv` or `fhirNdjson`), decoded as `csv`
  and encoded only when it is not, so a stored manifest keeps its bytes
  (`docs/fhir-datasets-plan.md`). `DatasetSpec.unknownFormat`: a stored value
  this server does not know, kept as written. `DatasetFormat.capabilities`
  (`DatasetCapabilities`: sample, stratum, partition, transforms, unit name),
  read through `DatasetSpec.capabilities`, which selects nothing for an
  unknown format (`docs/dataset-kinds-plan.md`).
- **Readers that branch on the format:**
  - **Selection reads `capabilities`, never `format`.**
    `DatasetMaterializer.materialize`: a spec whose capabilities select
    nothing is delivered as the source bytes, whatever it asks for.
  - `DatasetDeliveryMode.init`: such a spec is always `shared`. The Files
    panel row carries `datasetCapabilities` so its note reads the same rule.
  - `DatasetSpec.part(forDeal:)`, `TestProperties.hasPartitionedDatasets` and
    `DatasetDeals.withholdingUndealtParts` read `capabilities.partition`.
  - Two copies that must agree: `SupportFileRow` writes the sample
    capability on the row (`data-dataset-sample`), and
    `Public/support-files.js` reads it to hide the sample fields. The view
    also hides the per-student toggle and the "Course-wide rows" box of a
    spec that selects nothing.
  - **A name's format:** `DatasetFormat.candidates(forFilename:)` lists the
    formats an extension could be; `entersThroughLibrary` says which formats
    become datasets only through the library (FHIR). Promote, the save-time
    checks and the Files panel read these, not "ends in `.ndjson`".
  - **An unknown format** (written by a newer server): the spec decodes,
    re-encodes as written, delivers whole and is refused at save
    (`unknownFormatIssue`); every rebuild carries it (`set_dataset`,
    `withScope`, `withoutLibraryFields`), and `libraryFieldIssue` compares
    it. The zip upload carries such a spec through untouched. MCP and the
    download report `formatName` and `mediaType`, never `csv`. A bundle
    refuses an unknown format by name (`BundledDatasetFormatError`), so a new
    format needs no new bundle `schemaVersion`.
  - `DatasetSpecValidation.issue`: `capabilityIssue` refuses each setting
    the format's capabilities lack (for FHIR: a sample, a partition, a stratum
    and transforms); a FHIR spec needs a `.ndjson` name and a file that passes
    `FHIRNdjsonProfile`; a CSV spec refuses a name of a format that enters
    through the library.
  - `datasetSpecRefusal` reads the file for every FHIR spec, and the zip
    upload runs the same format checks (`datasetFormatRefusal`). Bundle
    import, clone and restore copy the manifest as it is, as for every other
    spec rule.
  - `datasetDiagnosticsReports` skips a FHIR spec: there is nothing to
    estimate when every student gets the whole file.
  - `CourseDatasetService` (P2): `create` and `addVersion` check a file by
    the dataset's format (`checkedFile`); a FHIR version stores a
    `DatasetDescription` envelope in `summary_json` (a row written before the
    envelope holds a bare summary, which reads the same), its patient count in `row_count` and no columns. Attach and
    update take the format from the library dataset, promote from the file's
    extension. `sourceIssue` refuses a spec whose format is not its dataset's,
    so the whole-manifest doors drop that source.
  - The clone (`copyLibrary`) copies the format and the summary. The bundle
    writes `schemaVersion` 3 when a dataset is not CSV
    (`CourseBundleManifest.schemaVersion(carrying:)`), and the import checks a
    FHIR version's bytes and recomputes its summary.
  - The staff download names the file and its type by the format; the
    student download sends the spec's media type.
  - A FHIR version's `row_count` is patients, not lines. MCP `get_dataset`
    reads `truncated` from the file's lines for FHIR, not from `rowCount`.
  - The pages (P3): the Datasets tab takes the format at create and words a
    version's `row_count` by it (`InstructorDatasetDetail.countText`). The
    dictionary route edits a FHIR version's summary
    (`updateFHIRDictionary`): the prose of each type and code, and the
    example. A new version and a bundle import carry that prose
    (`carryingNotes`). The Data page shows the summary and the example, and
    the student download is `mine.ndjson` for a FHIR spec (both names serve
    the same bytes). The upload page's data line says "every patient". The
    Files panel hides the sample fields on a FHIR spec, in the view and in
    `Public/support-files.js`, and the "Course-wide rows" box on a FHIR
    attachment. An `.ndjson` file that is not a dataset shows no per-student
    control, only "Move to course library" (`withLibraryStates`).
  - The MCP tools (P3): `create_dataset` takes `format` and refuses a
    filename of the other format by name; `get_dataset` reports `format` and
    the version's description (`DatasetDTO.summary`, the
    `DatasetDescription` envelope), and
    `get_dataset` shows resource lines with no header. `list_datasets`
    reports the format but not the summary, which can be large. The write
    tools return the summary of the one dataset they change.
    `update_dataset` edits a FHIR dictionary by `entries` and `example` and
    refuses `columns` on it, and the reverse. `attach_dataset` and
    `get_assignment` report an attachment's format as `format`
    (`AttachedDatasetDTO`); `get_support_files` reports it as
    `datasetFormat`, beside its other `dataset*` fields.
    The `DatasetToolSchema.format` enum derives from `DatasetFormat.allCases`.
- **Rules:**
  - A line of a FHIR file is never re-encoded on any delivery path.
  - Every rebuild of a `DatasetSpec` carries `format`, as it carries the
    library fields and `partCount`.
  - Only the library attach path sets the format
    (`DatasetSpecValidation.libraryFieldIssue`).
  - A library dataset's format is fixed at create; a version of another
    format is refused.
  - FHIR dictionary prose sits on an entry of the summary, so it can name
    only what the file holds. Anything that recomputes a summary carries the
    prose and the example pick from the one before it.
  - A place that must act differently per format switches over every
    format, with no `default` and no `==`, so a new format does not compile
    until it answers.
  - A new format updates every reader above, or says why it does not.

### Dataset transform kinds: `DatasetTransform.Kind`

- **Objects:** the kind of each step in a spec's `transforms`, and the bytes
  `DatasetMaterializer` writes for it.
- **Readers that branch on the kind:**
  - The Files panel edits one `missingValues` step only, in two copies that
    must agree: `datasetTransformsEditable` (`SuiteRowContexts.swift`) and
    `ownsTransforms` (`Public/support-files.js`). Any other spec renders
    disabled and its steps are carried through.
  - The divergence diagnostic folds the columns a `formatNoise` step names
    (`DatasetDivergence.swift`).
  - The MCP `set_dataset` description glosses each kind
    (`DatasetTransformProse.gloss`, an exhaustive switch).
  - The row-set test holds every kind to "a transform never changes which
    rows a student holds" (`DatasetDiagnosticsTests`, an exhaustive switch).
- **Rules:**
  - A new kind updates every reader above, or says why it does not.
  - A kind never changes a delivered byte of an existing kind: each step draws
    from its own stream, keyed on the step's index, kind and column.

### Dataset selection kinds and the deal number: `DatasetKind`, `dataset_deals`

- **Objects:** the selection kind of a spec (`rowSample`, `stratifiedSample`,
  `partition`), a partition's `partCount`, and each student's deal number in
  `dataset_deals` (`DatasetDeals`). On a class composite the deal number is the
  student's row in `composite_slots`.
- **Readers that branch on the kind:**
  - `DatasetMaterializer.select` and the overlap formula
    (`DatasetDiagnostics.overlap`), both exhaustive switches.
  - `DatasetSpecValidation.selectionIssue` and `datasetSpecRefusal`.
  - `DatasetSpec.isShared`, which the ranked-activity rule reads.
  - `TestProperties.variesBeyondPartitions`, the class corpus gate.
  - MCP `set_dataset`, which builds the kind from `partCount` and the stratum,
    and the Files panel, which hides the sample fields for a partition
    (`SupportFileRow.swift` and `Public/support-files.js`).
- **Rules:**
  - Every delivery path passes the deal number with the course seed
    (`DatasetDealNumberCallSiteTests`). A pinned run stores it on
    `SubmissionMaterialization.dealNumber`.
  - Staff, validation and the preview get 0 and are never dealt. A job with no
    student gets no number, so it reads the whole file. A composite spare
    pins its hole's slot.
  - On a class composite, `DatasetDeals` reads the slot and never deals
    one; the composite deals it in its own pool (`CompositeSlots`, per lab
    group). A grading path asks the composite for its inputs before the deal
    number. A path that does not grade holds a partition back to its header
    until the slot is dealt (`DatasetDeals.withholdingUndealtParts`).
  - A partition refuses the course scope.
  - The upload page names a partition as "one part of N"
    (`SubmitDatasetLink`).
  - Every rebuild of a `DatasetSpec` carries `partCount`, as it carries the
    library fields.
  - The MCP role cannot read `dataset_deals`.

### The course dataset library

- **Objects:**
  - `APICourseDataset.isPublished`.
  - A manifest dataset whose `source` names a library slug.
  - The student Data page (`StudentDataRoutes.swift`, `GET /data/:courseKey`)
    and its download of the student's own rows.
- **Rules:**
  - The student download goes through `StudentDatasetDelivery`. It calls
    `DatasetResolver.resolve` with the same inputs as the worker payload, the
    browser seed and the working copy. A new reader must use the same
    resolver.
  - Publishing a dataset controls only the Data page and the links to it. A
    download for an assignment follows the gate of that assignment
    (`isAssignmentEffectivelyOpen` or `studentMayViewClosedAssignment`).
  - The only link to the Data page is on the upload page (`SubmitPage`, set
    in `WebRoutes+Submission.swift`). The dashboard has none, so a change to
    that link decides whether students can reach the page at all.
  - A web Datasets tab write records a `dataset.*` audit row with `courseID`,
    so it shows in the course activity view (`CourseTimelineService`). That
    view reads the target from the `assignment`, `title` or
    `subject_user_id` metadata key, so `AuditLogger.recordDatasetWrite` sets
    `title` to the dataset name. A new course-scoped audit action must set one
    of those keys, or its row shows a bare UUID.
  - The edit page's Files panel, and the workbench's Files sheet, list an
    attached file (`SupportFileLibraryState.attachment != nil`) in the
    Datasets table, apart from the support files (`EditDatasetsBlock`), with
    the library's actions only, because the delete door refuses an attached
    file. A new action on a `SupportFileRow` must say which of the two kinds
    it applies to. `Public/support-files.js` finds rows by
    `tr[data-support-file]` in either table.

### The result: `TestOutcomeCollection` counts and the grade

- **Parallel paths.** Three places calculate the counts:
  - The native worker (`Sources/Worker/CollectionAssembly.swift`).
  - The browser runner (`buildCollection`). It calculates counts only.
  - The server (`reconcileBrowserCollection`). It calculates the points
    again, but keeps the counts from the browser.
- **Parallel paths.** These calculate the grade percent, and each must equal
  `GradePercent.of`, where only a full mark reads 100:
  - `gradePercent(from:)` in `Utilities/TierFilter.swift`.
  - `CollectionGradeFields` in `Utilities/CollectionGradeFields.swift`.
  - `GradeResultSummary.gradePercentValue`, from the result's grade columns.
  - `GradePercentSQL`, the SQL fold behind the dashboard, the roster and
    the grades CSV. `GradePercentFoldTests` runs it and the Swift fold on
    the same rows.
- **Parallel paths.** `gradeColumnsRows` (`BestGradePercentBySubmissionID.swift`)
  names the result's grade columns twice: in its raw SELECT and in its
  Fluent fallback. A new grade column goes into both.
- **Rules:**
  - `ResultIngestEffects` is the one ingest chokepoint. The worker path, the
    browser path and the tournament arena all use it. Put a new side effect
    of a result there, not in one path (#1708).
  - A browser result is authoritative, and a student can forge it
    (`docs/grading-integrity.md`). A feature that trusts a value in a result
    has the same risk.
- **The result page's count tiles are not these counts.** `ResultCountTiles`
  (`Routes/Web/SubmissionResultPresenter.swift`) puts each outcome in exactly one tile.
  A test that the dependency gate skipped counts once, as Skipped, and not
  also as Failed. The collection's `failCount` still counts it as a fail,
  and the API and MCP report the collection's counts. The difference is
  intended (UI audit #3007, finding 2). Do not "fix" one to match the other.
  A collection with no outcomes keeps its own counts on the tiles.

### Submission state words and "waiting": `SubmissionStatus.displayLabel`, `awaitsResult`, `badgeClass`

- **Defined in:** `Utilities/SubmissionStatus+Display.swift`, next to the
  enum's other `APIServer` code.
- **Readers:**
  - The result page. `SubmissionResultPresenter` sets `isPending` from
    `awaitsResult`, which decides the pending band and the poll.
  - The state poller. `SubmissionStateRegion` renders the band inline and as
    the `?fragment=state` response that `Public/table-poll.js` swaps in; a
    state that does not await a result renders the final marker that
    `Public/app.js` answers with a reload.
  - Both history tables (`SubmissionHistoryPage`,
    `StudentAssignmentHistoryPage`), through `displayLabel(forRaw:)` and
    `badgeClass(forRaw:)`.
  - The wardrobe grant in `WebRoutes+Submission`. It grants no item while
    the submission awaits a result, because the page shows no Earned toast
    then, and an item granted with no toast never gets one. The page and the
    grant must agree.
- **Rules:**
  - `awaitsResult` is the only "waiting" test. Do not test
    `status == .pending` by hand on a page or before a grant. If the page
    and the poller disagree, a page can poll forever or never poll. If the
    page and the grant disagree, an item is granted with no toast.
  - The re-queue guard in `flipSubmissionToPending`
    (`RunnerValidationService`) is not a "waiting" test. It asks whether the
    queue already holds the row (`.pending`, `.assigned`), and the server
    never writes `.running`.
  - A new `SubmissionStatus` case needs a `displayLabel`, an
    `awaitsResult` and a `badgeClass` answer. Only a state where something
    went wrong takes `tier-danger` (today `.failed`). Student words name no "runner" or "worker".
- **Trap:** the page once treated only `.pending` and `.assigned` as
  waiting, while the poller also waited on `.running`. A page first loaded
  in `.running` showed empty results and did not poll. After that fix, the
  wardrobe grant still tested `.pending` and `.assigned` by hand, so a
  `.running` retest granted an item with no toast (#3018 review).

### Data export state on the account page: `AccountExportStateRegion`

- **Defined in:** `Views/Pages/AccountPage.swift`.
- **Writers:** `APIDataExport.status`, set by the export task and by
  `DataExportRecoveryService`, which moves a stuck `pending` row to `failed`.
- **Readers:**
  - The account page renders the region while the row is `pending`.
  - `GET /account/export/status?fragment=state` renders it for
    `Public/table-poll.js`. Any state that is not `pending` renders the
    `data-export-final` marker.
  - `Public/app.js` reloads `/account` when the marker appears.
- **Rules:**
  - The page and the fragment must agree on "pending". If the fragment
    called a state pending that the page does not, the page would poll
    forever. The recovery sweep exists so that no row stays `pending`.
  - The plain JSON from `/account/export/status` is unchanged for any other
    request (#3007).

### Browser and native grades differ: `gradeSourceDisagreement`

- **Writers:** none. It reads the result rows: the browser path writes
  `source = "browser"` (`BrowserResultRoutes`), and every other row is
  native.
- **Readers:** the staff history of one student on one assignment, and the
  assignment roster (`studentsWithGradeSourceDisagreement`).
- **Parallel paths.** The roster's SQL finds the submissions with both
  sources, and the Swift rule then decides on those alone. The SQL must admit
  every submission the rule could flag.
- **Rules:**
  - A staff signal only (`docs/grading-integrity.md`, D8). It changes no
    grade, and the student's own history passes no disagreement.
  - A new result source that a browser builds must count as browser here.

### A new student submission: `SubmissionIntake`

- **Writers:** seven doors. The upload form, a GitHub commit, the two REST
  endpoints (`SubmissionRoutes`, course staff only), and the three notebook
  endpoints (`browser-result`, `runner-submit`, `browser-failover`).
- **Readers:** the attempt-number readers (First-Try-Perfect, the
  prior-attempt delta), Pathfinder (`awardFirstToSubmitRecords`), the
  operational diagnostics and job metrics, and the runner job claim
  (`WorkerJobClaim`).
- **Rules:**
  - `SubmissionIntake.accept` is the one intake chokepoint (#2768). Each door
    keeps its own checks (enrollment, `requireOpenStudentAssignment`, the
    grading mode). A new student door must run `requireOpenStudentAssignment`
    with `.submission` itself; nothing forces it. The intake owns the file write, the row, the attempt number
    and every effect of a saved row. Put a new effect of a new submission
    there, not in one door.
  - A `pending` row records the "accepted" and "enqueued" diagnostics, wakes
    the runner polls the server holds (`PendingWorkSignal.notify`) and wakes
    the local runner. A `complete` row (a browser result) does none of these,
    because no runner grades it.
  - Pathfinder goes to the owner of a `pending` row. A `complete` row's door
    (`browser-result`) awards it after it stores the result
    (`BrowserResultSideEffectOrderTests`). The REST doors save no owner, so
    they award nothing and count attempts per setup.
  - Every door that takes a notebook merges it with
    `mergedWithInstructorNotebook`, on the NIO thread pool.

### The working-copy tree: `Public/jupyterlite/files/users/<id>/<setupID>/`

- **Writers:** the seeder (`ensureUserNotebookWorkingCopy`, with the dataset
  files from `writeDatasetFiles` and the support-file symlinks from
  `linkSupportFiles`), the reset routes, `POST /testsetups/:id/notebook/save`,
  and, for a browser with the server drive on, the contents write routes
  (`Routes/JupyterLiteContentsRoutes+Write.swift`: PUT, POST, PATCH, DELETE).
- **Readers:** the contents GET routes, the notebook page (the
  `data-working-copy-mtime` stamp and `syncNotebookFromServerSnapshot` in
  `Public/notebook.js`), the staff preview, and the dataset fingerprint check.
- **Rules:**
  - A write route writes only under the caller's own `users/<id>/`, staff
    included, and never over or through a symlink (a support file or a shared
    dataset directory). `JupyterLiteContentsWriteRoutesTests` pins it.
  - A student reads one tree three ways, and the three must agree. The
    server drive reads the root `""` as `[users]`, `users` as
    `[users/<id>]`, then `users/<id>` as the real folder (the kernel walks it
    one level at a time); the IndexedDB drive reads the root only as
    `all.json`, which answers with the student's own folder. A change to one
    listing in `JupyterLiteContentsRoutes` must keep the other two consistent
    (`JupyterLiteContentsWriteRoutesTests`).
  - Every non-admin caller, course staff included, reads `users` as
    `[users/<id>]`, because a staff draft's kernel walks through it (#2925). A
    403 there kept the kernel from booting on WebKit (2026-11). Another user's
    folder is reached only by its path, through `mayReadUserFile`
    (`JupyterLiteContentsUserFolderTests`).
  - The file's mtime is the only reset signal. JupyterLab's save compares it
    with its last save and raises "File changed". The page's IndexedDB reseed
    reads it too, so it is skipped when the server drive is on: a drive save
    would otherwise read as a reset on the next visit.
  - A seeder never replaces a real file, so a write to a file the assignment
    provides would persist and no reset would repair it. The write routes
    therefore refuse every path in `StudentWorkspaceFiles.delivered` (the
    datasets and support files) and the `view-` and `preview-` notebook
    records, any path above or below one (compared without case), and a
    rename that would move one or the assignment folder itself
    (`WorkingCopyProtectedFiles`, `JupyterLiteContentsProtectedFilesTests`).
    A new kind of delivered file must join `delivered`, or the drive can
    write over it.
  - A student writes a working copy only while its assignment is open to
    them: a save, a rename and a new folder pass `requireOpenStudentAssignment`
    (#2927, `gateStudentWrite`), as the notebook reset does. Course
    staff are not gated, so their authoring and practice copies of a closed
    assignment still save (`JupyterLiteContentsAssignmentGateTests`). A file
    in a copy the gate would refuse reads as `writable: false` (`mayWrite`),
    so an editor open past the close does not autosave into the refusal.
  - A student's notebook save is stored without outputs
    (`NotebookOutputs.stripped`). Nothing on the server may read a student's
    outputs from the working copy: a submission carries its own notebook from
    the editor. Staff copies keep outputs, because the assignment and the
    solution are saved from them (`JupyterLiteContentsOutputStrippingTests`).
    Submit's fallbacks in `Public/notebook.js` (`loadNotebookForSubmit`), used
    when the editor frame cannot be read, read the saved copy, so a
    submission captured that way carries no outputs. Grading runs the code
    again; only the display of that submission lacks them.
  - A save that grows a student's files is refused past the per-user quota
    (#2926, `JupyterLiteContentsWriteLimits`). Course staff are not under it:
    their copies keep outputs, and the authoring draft's `(unsaved draft …)`
    backups accumulate where no route can delete them. The quota counts only what the
    write routes can write (`UserFolderUsage`): not symlinks, not the
    delivered files, not the `view-`/`preview-` records. A new kind of file
    the server writes into the tree must be left out of that count, or a
    student near the limit through it cannot save
    (`JupyterLiteContentsWriteLimitsTests`).

### The server drive and its opt-out: the `ck_server_drive` cookie

- **Writers:** the browser. The server drive is the default; `ck_server_drive=0`,
  set by hand, opts one browser out to the IndexedDB drive.
- **Readers:** `JupyterLiteConfigFlagMiddleware.serverDriveEnabled`, which adds
  `chickadeeServerDrive` to the served `jupyter-lite.json` and varies on
  `Cookie`; the Chickadee extension (`serverDrive.ts`), which registers its
  REST drive only when that option is set; and `Public/notebook.js`
  (`serverDriveActive`), which skips the IndexedDB reseed.
- **Rules:**
  - The three readers must agree: only the value `0` opts out.
  - The page decides too: the editor frame carries `data-server-drive`
    (`NotebookContext.serverDrive`), true on any editable copy: a student's
    own work, or a staff authoring draft of a published assignment (#2925).
    A closed assignment's locked copy, a new-assignment draft (no assignment
    row: its working copy *is* its stored notebook, read by
    `draftNotebookData`), a submission record and a preview stay on the
    IndexedDB drive. `serverDrive.ts` and `serverDriveActive` both require
    the attribute.
  - A staff copy of a published assignment on the server drive is a draft,
    not a view (`AuthoringDraftFiles`, `ensureAuthoringDraft`). The page load
    and `/notebook/source` keep it while the stored notebook equals its base,
    refresh it when it has no edits of its own, and keep unpublished edits in
    a dated backup beside it when both moved; the page links the newest
    backup for 14 days. "An edit" is authored content (`sameDraftContent`):
    kernel metadata, outputs and execution counts do not count. "Save to
    assignment" saves the editor first, rewrites the draft only when it
    differs (keeping a backup first), records the new base, and does not drop
    the other view's draft. A writer that replaces a staff draft without the
    editor (`createSolutionFromAssignment`) must record its base, or the next
    load backs the new draft up. On the IndexedDB drive (`ck_server_drive=0`)
    the staff copy is still a view, rebuilt on every load, which replaces a
    server-side draft without a backup.
  - A browser result writes the submitted notebook back to the student-view
    copy only on the IndexedDB drive. On the server drive the copy is already
    the student's work, and a rewrite under the open editor would raise
    "File changed" on the next save (`BrowserResultRoutes`,
    `StaffPracticeWriteBackTests`).
  - A file's model reports `writable` as the write routes would answer
    (`mayWrite` in `JupyterLiteContentsRoutes`), so JupyterLab opens a
    provided file, a record or another user's copy read-only and never
    autosaves into a refusal.

### Authoring draft bases: `<testSetupsDirectory>/authoring-draft-bases/`

- **Writers:** `ensureAuthoringDraft` (page load and `/notebook/source`) and
  `recordAuthoringDraftBase` ("Save to assignment",
  `createSolutionFromAssignment`).
- **Readers:** `AuthoringDraftFiles.reconcile`.
- **Rules:** one base per staff draft path, mirroring
  `users/<id>/<setupID>/<file>.ipynb`, outside the working-copy tree so the
  editor and the kernel cannot reach it. A base is the seed the draft was last
  in sync with; a missing base makes the next load compare the draft with the
  stored notebook directly. Nothing deletes a base when its setup or user goes
  away; an orphan is harmless. The dated `… (unsaved draft …).ipynb` backups
  sit beside the draft, in the owner's folder only, and nothing deletes them.

### Content versions and restore

- **Rules:**
  - A restore changes content only (`docs/assignment-versioning.md`).
  - After a restore, the assignment is closed, and every submission is graded
    again.
  - A restore changes the cache key. It does not change seeds.
  - The content is three artifacts: the manifest, the zip and the starter
    notebook. A new content artifact needs a decision for capture and for
    restore.

### Grading again and validation

- **Rules:**
  - `retestSubmissionsIfManifestChanged` compares the manifest hash with the
    hash of the last retest. A content edit reaches it through
    `finalizeContentEdit` and `ContentEditEffects`.
  - Runners claim fresh work before retests (#427).
  - Every lookup for "the newest validation row is the solution" filters on
    `.validation`. A `.starterValidation` run never sets `validationStatus`
    (`Sources/APIServer/CLAUDE.md`).
- **The workbench pill.** `WorkbenchAppBar` renders the validation pill once
  from `validationStatus`. `Public/workbench-rail.js` redraws it from
  `suite-outline.json` and asks again while the status is `pending`, or while
  the starter run is behind the solution run after a save (`pollDelay`).
  The rail's wording mirrors `pillText`; `workbench-poll.test.mjs` checks
  that they agree. A new `validationStatus` value needs wording in both, and
  a `pollDelay` case if a runner will settle it later.
- **Trap:** the workbench fetched the outline once after a save, while the
  run was still pending, so the pill said "Validating…" until a reload.
- **Trap:** the web support-file delete did not validate or retest (#2472).
- **Trap:** MCP `delete_support_file` ran the delete steps by hand and
  skipped the `dependsOn` check that the web delete ran (#2771). Both doors
  now call `deleteFileFromSetup` (`Services/SetupFileDeletion.swift`).

### The Overview notice: `Request.setOverviewNotice`, `takeOverviewNotice`

- **Writers:** "Create & validate" (`DraftAssignmentRoutes+NewAssignment.swift`)
  and "Save & validate" (`PublishedAssignmentRoutes+SaveEdit.swift`). Each
  leaves a one-shot notice in the session before it redirects to
  `/instructor` (`Helpers/Request+OverviewNotice.swift`).
- **Readers:** the Overview (`InstructorDashboardRoutes`), once.
  `Public/inplace-forms.js` sends the `X-Chickadee-Inplace` header that the
  writer reads.
- **Rules:**
  - On a page navigation (`Sec-Fetch-Dest: document`, or no header) the
    Overview takes the session notice, then prefers a `?notice=` query value
    when one is present. A background `fetch` (`Sec-Fetch-Dest: empty`), as
    `multipart-forms.js` makes when it follows the redirect, leaves the
    notice for the navigation that follows (#3040).
  - A request that carries `X-Chickadee-Inplace` sets no notice. Only
    `inplace-forms.js` sends it, on every in-place form in the workbench
    pane, which never shows the Overview. If a notice is set and no page
    navigation reads it, it shows on a later, unrelated visit.
  - The redirect location stays `/instructor`. Many tests pin it.
- **Test:** `OverviewNoticeConsumptionTests`, `OverviewNoticeFetchTests`,
  `OverviewNoticeInPlaceTests`.

### Authoring checks: `AuthoringCheckCatalog`, `AuthoringFinding`

- **Writers:** none. A check reads `AuthoringSnapshot` and changes nothing.
  The MCP loader fills it from the manifest, the starter notebook and the
  latest solution, variant and starter runs, and it evaluates the
  per-student expressions for the variant seeds.
- **Readers:** MCP `check_assignment`. Later, the model reviewers of #2747,
  which report in the same `AuthoringFinding` format. The loader in turn
  reads the validation submission and result, the `ValidationVariant` batch
  and `StarterValidationRun.latest`, so a change to how a variant batch is
  replaced or how a variant's status is set changes what
  `validation.variantFailed` reports.
- **Rules:**
  - A check reports. It never refuses a save. A rule that must refuse belongs
    in `ManifestCoherence.violations`, and `ManifestCoherenceCheck` then
    reports a manifest that still breaks it.
  - A check whose message states a visibility or points rule must agree with
    "Release and secret tiers" and "A manifest suite row". The course policy
    (the release hold) is not in the snapshot, so a message about it says
    "may", not "does".
  - A new check is one line in `AuthoringCheckCatalog.all`, with an id that
    stays stable once agents have seen it.
  - The loader reads every run through `MCPStudentDataBoundary`. The starter
    run is read on the owner pool, as `get_suite` reads it, because the
    least-privilege role sees only `validation` rows.
  - `starter.passesGradedTest` uses the workbench's rule
    (`InstructorSuiteOutlineBuilder`): starter and solution both pass, and
    the test is worth points. Both join outcomes to entries with
    `outcomesByScript(in:)`. Change the rule in both places together.
  - Whether the starter ran is `StarterValidationRun.failure(of:)`, which
    the workbench shows as "Starter didn't run". `starter.didNotRun`
    reports it, and while it is set the other starter checks find nothing.
  - Seed parity: `personalization.expressionError` evaluates each variant
    seed with the course seed and deal number that the variant run uses
    (`resolveAndCacheValidationMaterialization`): the seed as its own course
    seed, and dealt number `index` for variant `index`. Change both together.
  - `PersonalizationPlaceholders.used` is the one list of the names that
    content refers to, for `preview_personalization` and the check.
    `PersonalizationPlaceholders.declared` is a second list of the
    manifest's inputs, beside the pool in `PersonalizationSubstitution.resolve`.
    A new kind of input goes into both, or it reads as undeclared.
  - `timing.margin` takes a test's limit as `entry.timeLimitSeconds ??
    manifest.timeLimitSeconds`, the limit that the runner applies per script.
  - `achievements.neverAwarded` skips an award listed in
    `disabledBuiltInAwardIDs`, as every evaluator does, and reads Core's own rules
    (`allTestRefNames`, `isSweepEvaluableClassGoal`,
    `coveredItemsRequirement`, `coveredItemNames(inScopeOf:)`). It catches
    what `AchievementsEditing.validate` refuses at save, after a later suite
    edit or a hand-authored manifest. A new achievement rule goes into Core
    so that both read it.
  - What a student's working copy holds is `StudentWorkspaceFiles`: the
    support files it links, minus suite scripts, reserved notebooks,
    grader-only files and datasets, plus the datasets, which
    `writeDatasetFiles` places whatever their grader-only mark. `createSupportFileSymlinks` and
    `files.missing` both call it. `linkSupportFiles` makes the links, with
    the parent folders of a file in a subfolder, so a nested entry that
    `files.missing` counts as delivered is in the working copy. The browser runner's zip filter and the
    support-file download route compute their own lists; a change to what a
    student receives must reach all of them.
  - `files.missing` does not guess: when the setup zip cannot be found, it
    reports nothing and the loader adds a warning.
  - A part the loader cannot read becomes an entry in `warnings`, not a
    failed call. An empty `findings` list is a pass only when `warnings` is
    empty too.

### The ranking metric and class activities

- **Readers:**
  - `LeaderboardEntries`, from `ResultIngestEffects`.
  - `repairLeaderboardEntries` (`LeaderboardRepair`), which
    `LeaderboardRepairQueue` runs after a failed leaderboard write. It reads
    the stored collections and writes through `recordLeaderboardEntry`.
  - `ActivityMatches` and `Tournaments`.
  - `Sources/Worker/MatrixAggregation.swift`.
  - The leaderboard routes.
  - The live board's fast path (`docs/live-board-cache.md`):
    `LiveBoardFingerprint` aggregates `leaderboard_entries`, and
    `RosterSnapshot`, which `LiveBoardSnapshots` shares between refreshes,
    holds the ranked students' handles and birds.
  - The `activity.noMetric` authoring check (MCP `check_assignment`), which
    reads a leaderboard kind as `kind.aggregation == .leaderboard`.
- **Rules** (`docs/class-activities.md`):
  - A higher metric is better.
  - The metric is never credit, and it is not gated on the grade.
  - Only `.student` rows in the setup's own course get a rank.
  - A leaderboard row and a ranked class record (`updateRecordBadge`) move
    only through `writeBestSoFar`: one `INSERT … ON CONFLICT … DO UPDATE …
    WHERE` statement that inserts or raises them, so results landing at once
    cannot undo each other. A new writer of these
    rows raises them the same way. The exceptions are the retest recompute
    (`storeRecordHolder`) and the held records (`setRecordHolder`), which
    still read then write.
  - A ranking gate belongs in `recordLeaderboardEntry`, which the repair
    calls too; the repair repeats only the "build passed" rule that
    `ResultIngestEffects.apply` applies before it. `reachedAt` is when the
    metric was reached (the submission's time on a repair), never when the
    row was written: ties and `LeaderboardGroupScope.studentGroup` read it.
  - `ResultIngestEffects.bestEffort` returns whether its effect succeeded,
    for an effect that has a repair. Only the leaderboard has one.
  - A metric board's refresh is answered 304 when its ETag
    (`LiveBoardETag`) has not changed. A new input to the rows of a board
    that takes the fast path (`WebRoutes.takesLiveBoardFastPath`) must enter
    the fingerprint, the roster snapshot or the tag, or the refresh shows the
    old board until the tag's 30-second bucket turns over. A kind whose board
    reads another table stays off the fast path.
  - `HotPathRoute.leaderboardRefresh` matches the board's path whatever the
    kind, the page load included. Only a 304 skips its `request_metrics`
    row, so a built board stays visible to `get_request_metrics` and the
    request series.
  - The wall's `data-poll-until` is read once when the page loads. Its value
    must never be earlier than a window that staff could extend
    (`PresentModePresentation.pollUntil`).
  - Connect a new accumulator at both ingest paths. An accumulator on one
    path shows only the half of the class that one substrate grades, as if it
    were the whole class.
  - For an activity that runs per lab group, a leaderboard result goes to
    `group_leaderboard_entries` under the group of the session the student
    submitted in, and a submission with no open joined session does not
    rank (docs/lab-groups.md, slice 3a). A new ranking writer must read
    `ActivitySessionStore.sessionAtSubmission` the same way, or
    `ActivityKind.canRunPerGroup` must stay false for its kind. Every
    reader of the per-group behaviour reads `ClassActivity.isPerGroup`, never
    the raw `runsPerGroup` flag. The `highestMetric` class record stays
    course-wide on purpose: a per-group result can take it from a student in
    another lab.
  - The hill of a per-group activity is the group's
    (`group_activity_champions`, slice 3b). The claim and the result path
    both resolve it with `Hill.of`, from the same submission, so the champion
    check reads the row the claim staged. A new reader or writer of a hill
    goes through `Hill`, never straight to `activity_champions`. A per-group
    hill awards no champion class record, and `ActivityAuthoring.setActivity`
    seeds none for it.
  - The round robin of a per-group activity plays the students in the
    challenger's session (`chooseClassmates`), and its standings row carries
    the session's group (`activity_standings.group_id`, slice 3c). A reader
    of the standings passes a group to `rankedStandings` (nil reads only the
    whole class's rows, never a lab's); the badge signal
    ranks a student in the group of their own row while the activity runs
    per group, and among the class rows otherwise.
  - A tournament of a per-group activity is one run per lab group
    (`tournament_runs.group_id`, slice 3d), entered by the group's session.
    A new run supersedes only its group's run; a reader passes a group to
    `latestTournament` (nil reads only whole-class runs). The arena plays
    every running run of the assignment. A lab's winner holds no class
    record, `setActivity` seeds none for a per-group tournament, and MCP
    `run_tournament` starts no per-group run. A write that changes the
    scope supersedes the running runs of the other scope
    (`supersedeRunningTournaments`): `setActivity` and the MCP version
    restore. A new writer of `runsPerGroup` must do the same. Remove does
    not touch a run in progress: its entrants are frozen.
  - A class composite of a per-group activity deals each group its own
    slots (`group_composite_slots`, slice 4a) through `CompositePool`. A
    reader of slots goes through `CompositePool` (`dealt`, `dealtSlot`),
    never straight to `composite_slots`, and a reader of the image passes a
    group to `CompositeSnapshot.Scope`. A lab's tiles and spares cover
    their slot in `group_class_item_coverage` (slice 5b). A lab's spares are in `group_composite_spares` (slice
    4b): a reader of spares goes through `CompositePool.spares` or
    `CompositePool.spare(submissionID:)`. A per-group round robin
    awards no standings-leader record, and `setActivity` seeds none for it.
  - An activity whose kind compares students (`ActivityKind.comparesStudents`)
    accepts only shared data (`DatasetSpec.isShared`). The rule is in
    `ManifestCoherence`. A new door that writes an activity or a dataset spec
    must call `ManifestCoherence.violation(for:introducedBy:in:)`
    (`docs/datasets-course-library.md` §4.11). The web `PUT /datasets`
    routes and MCP `set_dataset` call it through `applyDatasetsEdit`
    (`Services/DatasetsChange.swift`), the one dataset-spec edit (#2771). The bundle import, the
    version restore, the clone and the draft publish copy a whole manifest
    and run no coherence rule, so an existing pair passes through them.

### Lab meeting times: `course_group_meetings`, `course_groups.class_number`, `course_group_sets.schedule_*`

- **Writer:** `LabScheduleService.store`, after a read of UW's Schedule of
  Classes (docs/lab-groups.md, "Lab times"). Two triggers: the Groups tab's
  "Fetch lab times" button (`POST /instructor/groups/lab-times`, TA+) and the
  hourly sweep, which re-reads a LEARN-synced set when `schedule_checked_at`
  is older than 23 hours. It replaces every active group's meetings in one
  transaction, under a row lock on the set.
- **Also writes:** `LearnGroupSyncService` sets `schedule_checked_at` to nil
  when a sync adds or renames a group, so the next sweep tick reads the times.
- **Readers:** the Groups tab (each lab row and its roster) and the student's
  group chip on the leaderboard. Staff and the board's poll fragment skip the
  read.
- **Rules:**
  - The group's name is the match key ("Lab 101"). Renaming a group drops its
    times at the next read; a group with no matching section shows none.
  - A failed read writes only `schedule_error` and `schedule_checked_at`. It
    never clears stored times.
  - There is no room column and must never be one: UW removed rooms from
    public data for campus safety.
  - The meetings of a soft-removed group stay in the table and nothing reads
    them.

### Lab groups and per-group sessions: `runsPerGroup`, `activity_sessions`

- **Writers:**
  - `CourseGroupStore`: the Groups tab, the roster import and the Students
    tab's Group column write memberships. `removeGroup` also ends the
    group's open sessions.
  - `CourseGroupStore.setSource`, from the Groups tab (`POST
    /instructor/groups/source`, after the picker at `GET
    /instructor/groups/learn-source`), changes where the course's set reads
    its groups: the Sections, or one LEARN group category (`learnGroups`,
    `external_id` = the D2L category ID). Choosing either syncs at once.
    It always writes `external_id`, to nil for manual and the Sections.
  - `CourseGroupStore.applySync`, from the LEARN group sync
    (`LearnGroupSyncService`, every ten minutes), the Groups tab's "Sync now"
    and source switch, and a first sign-in that claims a pre-enrolment
    (`runLearnGroupSyncAfterClaim`, at most one run per course per 45 s,
    per process), replaces a synced set's
    groups and all its memberships. A group that LEARN no longer lists
    loses its members, and is removed as `removeGroup` removes it only when
    it never held a session. An empty group list or classlist changes
    nothing. It re-reads the set in its transaction and refuses
    (`setNotSynced`) a set whose source or category changed during the LEARN
    reads. Nothing serialises two syncs of one set: the second can fail on a
    unique key, roll back and be logged. In the same transaction it replaces
    the set's `pending_group_placements`: the LEARN lab of each pending
    pre-enrolment, never a membership (`docs/lab-groups.md`, "Pending
    students"). A removed group, a change of source, a sign-in and a removed
    pre-enrolment drop those rows.
  - `CourseGroupStore.placeClaimedStudent`, from `resolvePendingPreEnrollments`
    (sign-in) and the Students tab's Register, writes one membership per
    pending placement of the claimed pre-enrolment, in a synced set where the
    student is in no group yet.
  - Readers of `pending_group_placements`: the Groups tab (counts and lab
    rosters) and the Students tab's Group column, for pending rows only. No
    count of members, no ranking, lab goal or session reads them: a pending
    student is never a member.
  - `ActivitySessionStore.open` and `close`, from the present page's Start
    and End (`WebRoutes+Sessions.swift`).
  - `ActivitySessionStore.join` (`/join`) writes attendance, and places a
    student in no group of a manual set in the session's group. A wrong code
    writes a `login_attempts` row (scope `join_failure`).
  - `ActivitySessionStore.remove`, from the staff attendance page, sets
    `removed_at` on an attendance row, and deletes the student's rankings in
    the group: `group_activity_champions`, `group_leaderboard_entries`,
    their `activity_standings` row for that group, and their
    `group_composite_slots` row, composite tile and finished spares (with
    their jobs) in the group. A spare still grading stays, so the runner's
    report finds its job.
  - `ActivityAuthoring.setActivity` sets `ClassActivity.runsPerGroup`.
- **Readers:**
  - The submission gate (`requireOpenGroupSession` in
    `Routes/StudentAssignmentRequestGates.swift`), through
    `ActivitySessionStore.hasJoined`.
  - Ranking, through `ActivitySessionStore.sessionAtSubmission` and
    `currentSession`.
  - `LeaderboardGroupScope.studentGroup`, which picks a student's board.
  - `chooseClassmates`, which plays the students of the challenger's session.
  - `GroupSessionPanel` on the present page, and `SessionAttendancePage`.
  - `CompositeLabsPresentation` on the staff leaderboard (slice 4c), which
    shows each lab whose session has ended (`closed_at` in the past).
  - The data export (`gatherGroups`, `gatherSessionJoins`).
- **Rules** (`docs/lab-groups.md`):
  - A per-group activity has no session window: each group's session is its
    clock. `ActivityAuthoring` refuses both together, and a class composite
    that has dealt a slot cannot change scope.
  - Only attendance counts: membership does not let a student submit. A
    join from before a session's latest start, or a removed one, does not
    count. But membership limits the join: a member joins only their own
    group's session, and the join refuses another lab's code
    (`ActivitySessionError.otherGroup`). The gate lets in any student who has
    ever joined one of the activity's sessions and was not removed; ranking
    still needs an open joined session at the submission's time. A new reader
    of attendance must skip a row with `removed_at` set.
  - The join code is derived from the session's secret and the time; it is
    never stored. A reopen draws a new secret.
  - Remove undoes a group placement that the student's join made
    (`placed_in_group`), and only while that is still their group.
  - The network columns (`presenter_network`, `join_network`) hold the
    network part of an address (`ClientNetwork.prefix`), never the address.
    The "Other network" mark is a flag for staff; no gate reads it.
  - Sessions read the course's first group set only.
  - Only a manual set is written by hand, and only a synced set by the
    LEARN sync (`setNotEditable`, `setNotSynced`). A sync replaces every
    membership of its set, so a new writer of a synced set's memberships
    loses its rows at the next sync. A removed group counts for nobody (its
    joins, its board and its class-goal bonus go), so an automatic writer
    must not remove a group that held a session.
  - A source change (`CourseGroupStore.setSource`) changes only the source
    and its `external_id`, never the set's name:
    the groups and memberships change at the next sync, and a group made in
    Chickadee keeps its row by matching a LEARN group of its name (LEARN's,
    or the shortened Quest name). The sync names a Quest class-section group
    "Lab 101" unless that would clash with another lab of the set, so
    readers that print a group's name (data export, attendance title) can
    see it change at a sync; everything else keys on the group id. When the
    change succeeds, `endJoinPlacements` clears `placed_in_group` on the
    set's attendance rows, because the join places a student only while the
    set is manual. A failed first read keeps them. A switch from one LEARN
    source to another leaves the old source's labs that held a session as
    empty active groups (the rule above), since their external IDs name the
    old source.
  - `LearnGroupSyncService` reads `external_id` to pick the category of a
    `learnGroups` set, and the picker reads it to check the current one.
  - `APICourseEnrollment.brightspaceSection` and
    `APICourse.brightspaceSectionCategoryID` are retired: nothing reads
    them since `MoveLearnSectionCategoryToGroupSet` was deleted. A student's lab goes
    out in the data export as a group membership (`gatherGroups`).
  - Staff are never gated, as with the window.
  - Every write that turns `runsPerGroup` off ends the open sessions:
    `ActivityAuthoring.setActivity` and the MCP version restore. A new writer
    of the flag must do the same, or turning it on again brings back an
    earlier lab's code.
  - A clone and a bundle import clear the flag (see Cloning).
- `POST /api/v1/submissions` checks enrollment only, so it skips this gate,
  as it skips the window. That route is course staff only, and staff are
  never gated.

### The client address: `clientIPAddress` and `Request.clientNetwork`

- **Readers:** the login rate limit (`ip` key), the MCP OAuth rate limit,
  the audit log's `remote_addr` (`auditRemoteAddress`), and the lab-group
  session networks (`Request.clientNetwork`).
- **Rules:**
  - `X-Forwarded-For` is read only when `trustForwardedProto` is set.
  - Both take the LAST entry, the one nginx appended
    (`$proxy_add_x_forwarded_for`) after whatever the client sent. The
    first entry is the client's to choose. `clientIPAddress` read the first
    until the 2026-11 security audit, which let any caller dodge the per-IP
    login limit with a fresh header per request.
  - A second proxy hop in front of nginx makes the last entry that proxy's
    address, so every user would share one rate-limit key.
  - A change to either reading changes every reader of it. A front proxy
    other than the repository's nginx can change which entry is real.

### Rate-limit rows: `login_attempts`

- **Writers:** the login rate limit (`LoginRateLimitMiddleware`: scopes `ip`
  and `user_failure`), `/join` (`ActivitySessionStore`: scope
  `join_failure`, keyed by user id) and the editor's contents write routes
  (`ContentsWriteRateLimitMiddleware`: scope `contents_write`,
  keyed by user id, #2926).
- **Readers:** each writer reads its own scope only.
- **Rules:**
  - Every reader filters by `scope`. A new scope is a new string constant in
    `LoginAttempt.Scope`, never a reuse of another feature's.
  - `purgeStale` removes rows of every scope by age (an hour or the lockout
    window, whichever is longer). A window longer than that needs a change
    to the sweep.
  - No row has a foreign key, so a deleted user's rows stay until the sweep
    (`docs/operational-diagnostics.md`).

### Foreign-key indexes: `ForeignKeyIndexCoverageTests`

- **Writers:** every migration that adds a foreign key.
- **Readers:** the `ON DELETE` action of each foreign key, which reads the
  referencing table once per deleted row.
- **Rules:**
  - A new foreign key needs an index that leads with its column, or an
    entry in the test's `unindexedOnPurpose` list under the group that gives
    its reason. A later migration that indexes a listed key removes it from
    the list, or the test fails on the stale entry.
  - Index the keys whose referenced rows are deleted in bulk: submissions,
    setups, assignments. A key to a user or a course on a table that takes
    a row per request or per job stays unindexed (`CreateForeignKeyIndexes`,
    `docs/database-performance.md`).

### One row per scope: `CreateUniquenessIndexes`

- **Writers:** `startTournament` (`tournament_runs`),
  `BrightSpaceCredentialStore.save` (`brightspace_credentials`),
  `upsertValidationVariant` (`validation_variants`), and
  `CourseGroupStore.createSet` and `setSource` (`course_group_sets`).
- **Readers:** the tournament result path and lists (the running run of a
  setup and group), `BrightSpaceClientRegistry` (the credential of a scope),
  the validation readers (`GetValidationResultTool`,
  `AuthoringSnapshot+Loading`, the instructor list), which expect one batch,
  and every lab feature, which reads the course's first group set.
- **Rules:**
  - A unique index holds each rule: one `running` run per setup and group
    (`NULLS NOT DISTINCT`, so the whole class is one scope), one credential
    per user or the deployment, one variant per setup and index, one group
    set per course.
  - A writer that replaces the row of a scope takes a per-scope advisory
    lock in its transaction, or upserts, so two requests at once serialize
    instead of failing on the index; a group-set create that loses the race
    uses the set that won. A new writer of these tables does the same.

### Grade-push queue rows: LTI and BrightSpace sync flags

- **Writers:** `LTIGradeSyncQueue.markPending` (one upsert per chunk),
  `flagStudentForBrightSpaceSync`, `requeueForImmediateSync` and
  `clearPendingFlag` (one `UPDATE` per table, not a model save).
- **Readers:** the LTI and BrightSpace sweeps, and the LMS pages.
- **Rules:**
  - A row that is already pending keeps its `pending_since`, so a stream
    of new results cannot hold a push back forever. Setting a row pending
    again clears its error and failure reason.
  - The bulk writes bypass Fluent, so they do not bump `updated_at` on
    `grade_overrides`. Nothing reads that column for sync; a reader that
    needs it sets it in the `UPDATE`.
  - A grade override set or cleared runs its push requests inside its own
    transaction. They touch only the database; a push that calls the LMS
    belongs in a sweep, never in that transaction.

### Notebook-check kind support

- **Parallel paths:** `notebookCheckKindIsSupported` and
  `validateKindSupport` (`Utilities/NotebookCheckValidator.swift`). Both
  record which kinds each language supports. A change must go to both.

---

## Identity, access and student data

### The per-course role: `CourseRole`

- **Active-course resolution:** `resolveActiveCourse`
  (`Helpers/Request+CourseContext.swift`) owns auto-enrollment in `.auto`
  courses and the session's `activeCourseID`. `NavCourseContextMiddleware`
  runs it for every page request but not for an `/api/` path, so an `/api/`
  handler that needs the active course calls it itself.
- **Writers:**
  - `saveSeededEnrollment` and `ensureSeededEnrollment`, for every new
    enrollment: login, enrollment, CSV, staff provisioning, bundle import, a
    new term, the MCP account, auto-enrollment in `.auto` courses, and LTI
    launch.
  - `CourseEnrollmentService`: unenroll, set role and staff invite, for the
    instructor roster and the admin pages alike (#2770). The caller is the
    admin bypass of the last-instructor guard. The staff invite makes a
    placeholder account only when `staffPlaceholderAllowed` is true.
- **Readers.** All of them go through `courseRole(of:inCourse:db:)`:
  - `requireCourseRole` and `requireCourseEnrollment`.
  - `isCourseStaff` and `isStaffAnywhere`.
  - `evaluateCourseWrite`.
  - The cached versions for each request, such as `cachedCourseRole`.
  - The MCP `ToolContext` checks.
  - `ActiveCourseStaffMiddleware`.
  - `AvatarStore.courseStaff`.
  - `courseRole` reads the row through `CourseRoster.enrollment(of:in:on:)`.
    A new read of one user's row uses it too.
- **Rules:**
  - Every call site states its minimum role. Nothing has a default.
  - The students of a course are `CourseRoster.studentIDs` (and
    `studentIDsByCourse`). The rule is `CourseRoster.isStudent`: a
    `student` row, a NULL row and a row with an unknown role are students.
    Do not filter `roleRaw` in a query to find students (#2720).
  - An instructor write to the active course starts with
    `requireActiveCourseForWrite` or `activeCourseForWrite`. Both run
    `evaluateCourseWrite`, which returns the course it loads.
  - A TA authors content and grades. An instructor manages the course.
  - An admin bypasses the role check. But an admin's MCP agent can reach only
    the courses that the MCP account is enrolled in (#1942;
    `docs/multi-course-roles.md`).
  - The server reads the role again on every request. A role change or an
    unenrollment applies on the next request.
- **Rule:** the BrightSpace binding is an instructor action (#2710). Three
  paths read it and must agree: the six course-level handlers on the LEARN
  tab (`activeCourseForWrite(atLeast: .instructor)`), the per-assignment
  grade-item and push-all handlers (`loadAssignmentForWrite(atLeast:
  .instructor)`), and `BrightSpacePagePresenter`, which hides each control
  from a viewer that `evaluateCourseWrite` refuses at `.instructor`.
- **Rule:** the assignments dashboard shows a control only to a viewer whom
  its route accepts (#2743). `CourseRoleFloor` holds the floors for
  assignment creation, the assignment lifecycle and section management. The
  route handlers and `DashboardControls` (which `AssignmentsPage` and
  `CourseItemRow` read) use the same constants. One parallel path is in
  JavaScript: `section-items-dnd.js` posts the assignment move to another
  section, so the page sets `data-assignment-moves="locked"` for a viewer
  below `manageSections`. A new dashboard control that calls an
  instructor route reads a `CourseRoleFloor` constant.
- **Trap:** some handlers had comments that said "instructor", but they had
  only the area gate (#1448). `RouteAuthorizationMatrixTests` now finds a
  route under `/instructor` or `/courses` that has no minimum role.
- **Rule:** every caller of `isStaffAnywhere` states `includingArchived`
  (#2663).
  - `false` for the JupyterLite contents tree, where a `true` answer opens
    the authoring tree. A TA in a past term is a student there, as in
    `AvatarStore.courseStaff` (#1756).
  - Another user's folder under `users/` is never opened by
    `isStaffAnywhere`. `mayReadUserFile` admits the owner, an admin, or
    course staff of the setup's live course, for both the static files and
    the contents API (#2895). Before #2895 a TA in one course read every
    course's solution notebooks there.
  - `true` where a per-course check follows: MCP eligibility and the OAuth
    content consent. An instructor whose only course is archived can still
    read it through MCP (`MCPArchivedWriteBlockTests`).

### The deployment role: `UserRole`

- **Rules:**
  - The values are `user`, `admin` and `mcp`. There is no global instructor
    (#417).
  - An LTI launch never gives admin. It never changes an existing enrollment
    (`docs/lti-1-3.md`).

### Course identity: code, term and `urlKey`

- **Resolvers:**
  - The web: `findActiveCourse(byKey:viewer:on:)`.
  - MCP: `resolveMCPCourse`.
  - Uniqueness: `courseCodeConflict`, which checks a new code against
    `CourseCodeSyntax` and `ReservedCourseKeys`, and then every code against
    `activeCourseCodeIsTaken` (with `courseKeysCollide`). Create, edit,
    clone, new term, import, un-archive and the `-COPY` generator call it. A
    new door calls it too, never one check alone.
- **Rules** (`docs/course-terms.md`):
  - Do not add a lookup by code only.
  - On the web, the viewer's own course wins. Then the newest term wins.
  - MCP refuses a write through a code that names more than one course.
  - Every MCP result names `courseKey` and `courseTerm`.
- **Traps:** key collisions (#2227). Un-archive and the unique index (#1777). A code equal to the first
  segment of any fixed route (#2666): the router prefers a constant segment and
  never backtracks, so the course loses its vanity links. The reserved set is
  read from `app.routes.all`, and the `courseKeyShadowed` health rule reports
  an active course that holds one. A code with a character a link cannot carry,
  such as `/` or `?`: the link splits or ends there, so it is a 404. A space
  works: RoutingKit decodes each parameter.
  `courseCodeNotURLSafe` reports such a course.

### Cloning: `CourseCloneService.clone` and `cloneAssignment`

- **Rules:**
  - The course clone and MCP `clone_assignment` share
    `AssignmentAuthoringService.cloneAssignment`.
  - A clone starts closed, with no dates and with the reveal off. The course
    clone sets enrollment to closed.
  - A clone does not copy enrollments, LMS, BrightSpace or GitHub bindings,
    submissions or history (`docs/course-terms.md`).
  - A new field on an assignment or a course needs a decision: copy it or
    reset it. Make the decision in both clone functions.
  - A bundle export and import is a full restore (#1737, #2166). A new field
    needs a decision there too.
- **Traps:**
  - `.auto` enrollment let students from the last term in (#1780).
  - An old activity window refused students (#2189).
  - A per-group activity in a course with no groups refuses every student.
    A clone and a bundle import clear `runsPerGroup`, because neither copies
    group sets.
  - The two clones once copied different policies (#1738).
  - A rollback left orphan files (#1743, #2168).

### The AI-feedback gates: `aiFeedbackEnabled`

- **Writers:**
  - The admin course toggle.
  - The instructor assignment toggle. It refuses when the course gate is off.
- **Readers:**
  - `ReflectionFeedbackService.gatesOpen`.
  - `MCPStudentDataBoundary.gatedFeedbackSetup`.
  - Several instructor and student routes.
  - The RLS policies in `deploy/sql/mcp-least-privilege-role.sql`.
- **Rules:**
  - No MCP tool sets either gate (`MCPAIFeedbackGateTests`).
  - The feedback handle is for one student and one assignment. It is not the
    avatar handle (`docs/ai-assisted-feedback.md`).
  - A clone does not copy either gate. Keep it so, unless someone decides
    otherwise.

### The MCP student-data wall: `MCPStudentDataBoundary`

- **Rules:**
  - An MCP tool reaches student submissions only through the boundary. The
    boundary allows validation runs and the gated feedback accessors
    (`Sources/APIServer/MCP/CLAUDE.md`).
  - When you enroll the MCP account in a course, its reach becomes wider.
    When you unenroll it, the reach stops on the next call.
  - A new table that the boundary reads needs its grant and its RLS policy
    (`MCPLeastPrivilegeGrantSyncTests`; #1176).
  - The admin diagnostics MCP returns allowlisted records that the code
    builds by hand. The test for each tool asserts that a seeded student does
    not appear (`docs/admin-mcp.md`). Nothing checks that a new admin tool has
    that test.

### The MCP owner pool: `ToolContext.mainDB`

- **Writers and readers:** everything on the owner pool, as `mainDB` or as
  `request.db`: the personalization seeds (`update_global_inputs`,
  `update_section_variables`, `preview_personalization`), the content-edit
  re-grade, version capture, the version tools and restore, the
  `set_activity` lock count, version v1 of `create_assignment` and
  `clone_assignment`, the copied reference solution of `clone_assignment`,
  the starter run of `get_suite`, the start of a `run_tournament` run, and
  the reference render jobs of `set_activity` with `prepareReference`, and
  the staged uploads of `begin_upload` (`mcp_uploads`).
- **Rules:**
  - A step that the `chickadee_mcp` role is denied runs on `mainDB`, not on
    `ToolContext.db`. A new MCP step on an ungranted table needs a choice:
    a grant in `deploy/sql/mcp-least-privilege-role.sql`, or `mainDB`.
  - `mainDB` has no row-level security. A read there that returns rows to
    the agent must select the instructor's own rows with an in-app filter,
    and a test must show that a student row does not come back
    (`MCPOwnerPoolRoutingTests`).
  - `MCPRoleDatabase` models the role in tests. A tool that touches a table
    the role cannot use passes on the test databases unless a test runs it
    through the stand-in.

### Staged MCP uploads: `mcp_uploads`

- **Writers:** MCP `begin_upload` (`MCPUploadService.begin`), the upload URL
  `PUT /mcp/uploads/:uploadID` (`MCPUploadRoutes`, `MCPUploadService.receive`),
  the write tools that consume an upload (`consumeMCPUpload` in
  `author_script`, `create_dataset`, `add_dataset_version`), the expiry purge
  in `begin` and the hourly MCP OAuth reaper (`reapExpiredMCPOAuthRecords`).
- **Readers:** `MCPUploadService.load`, from the same three write tools.
- **Rules** (`docs/mcp-file-uploads.md`):
  - An upload belongs to one grant (token subject plus OAuth client) and one
    course. `load` answers another grant as if the id did not exist.
  - The cap is `SupportFileURLFetcher.maxBytes`, shared with `sourceUrl`; a
    change to one changes both. The route's body limit is the same constant.
  - The bytes must be UTF-8. A write tool that later accepts binary bytes
    must not rely on the PUT having checked anything else.
  - A write consumes the upload only after it succeeds. A new consumer must
    keep that order, or a refused write costs the agent its upload.
  - The table is on the owner pool (`mainDB`). The `chickadee_mcp` role has no
    grant on it.
  - The upload token travels in the `Authorization` header, never in the
    path. Vapor's route logger (into the admin `query_logs` buffer) and
    `RequestTimingMiddleware` (into `request_metrics`) record paths, so a
    secret in a path reaches the admin diagnostics surface.

### The MCP transport gate: `MCPTransport.admit`, `mcpModernTransportRejection`

- **Writers:** none. It decides per request, before any dispatcher runs.
- **Readers:** both MCP endpoints, through `MCPTransport.serve`: the content
  `/mcp` (`MCPRoutes`) and the admin `/admin-mcp` (`AdminMCPRoutes`). A rule
  added here changes both.
- **Parallel paths.** `mcpResponseStatus` maps an error code to the HTTP
  status for both the transport's own rejections and every dispatcher answer.
  A new protocol-defined code needs a status there too.
- **Rules** (`Sources/APIServer/MCP/CLAUDE.md`, #1218):
  - The era is resolved per request: modern `_meta`, or a modern
    `MCP-Protocol-Version` header, makes a request modern. Nothing else does.
  - At the modern revision, a version header that differs from the `_meta`
    version is a HeaderMismatch (-32020). That check runs before the
    supported-version check (-32022).
  - A method the modern revision removed (`MCPMethod.removedInModernRevision`:
    `initialize`, `ping`) is a 404 with -32601 for a modern request. A legacy
    request still reaches it. Refuse it here, not in each dispatcher, so the
    two endpoints cannot drift.
  - The official MCP conformance suite checks these rules at both revisions.

### The avatar handle: `users.avatar_handle`

- **Writers:** `AvatarStore.ensureHandle` and `redrawHandle`.
- **Readers:**
  - The leaderboard, through `AvatarIdentity`: the ranking rows, the
    hill's champion and the viewer's card.
  - The composite board and its snapshot.
  - The account page and the staff student lists.
  - The data export.
- **Rules** (`docs/student-avatars.md`):
  - Only students get a handle.
  - Only course staff (TA and up) can find the student for a handle.
  - A handle never comes from identity data.

### Wardrobe unlocks: `wardrobe_unlocks`

- **Writers:**
  - `WardrobeUnlockStore.grantEarned` and `grantNew`, when the account page or
    a result page loads. They store what graded work earns.
  - `WardrobeUnlockStore.grantFound`, from `POST /account/wardrobe/found`
    (`Routes/Web/AccountRoutes+Found.swift`). The Konami script
    `Public/quantum-cats-egg.js` posts it.
  - `AchievementAwardStore.grantWardrobeRewards`, when the student's own
    result page loads and an individual assignment achievement with a
    `wardrobe` reward is satisfied (docs/achievement-rewards.md, S2). It
    writes `source` and `label`, and an award ledger row, which a course
    `achievementsEarned` condition counts like any assignment award. It
    does not grant while the submission is pending, because the page shows
    no Earned toast then.
- **Readers:**
  - The "Your bird" card (`AvatarPickerContext`) and the avatar save
    chokepoint (`AvatarCustomization.isOpen`), which offer and accept only
    stored items. The card reads `label` for "how you earned it"
    (`WardrobeUnlockStore.grantLabels`).
  - The result page's Earned toast, which shows what `grantNew` stored.
  - The data export.
  - Indirectly, every page that draws a bird: a worn ring shows on
    leaderboards and rosters (`AvatarPresentation`).
- **Also reads `WardrobeItem.allCases`:** the course Achievements tab's
  "Built in" list (`BuiltInRuleRow`), found items included and grantable
  items left out.
- **Rules** (`docs/student-wardrobe.md`, 6b and 6c):
  - A stored unlock is never taken back.
  - `earned(by:)` never returns a found item, and `grantFound` refuses an
    earned one. `grantEarned` counts only earnable items when it decides to
    skip the progress queries, and `grantNew` never returns a found item. A
    new found item needs no change to the grading path.
  - A grantable item (`WardrobeItem.grantable`) has no built-in rule:
    `earned(by:)` never returns one, `grantEarned` skips it when it decides
    to skip the progress queries (`hasBuiltInRule`), and `grantNew` never
    returns one. Only a `wardrobe` achievement grants it, and the result
    page's toast shows it with the achievement's name.
  - Course staff wear the staff ring: no surface offers them a ring to wear.
    The result page's toast skips ring items for them, and the layout
    renders them no found-ring toast (`CurrentUserContext.foundRingToast`).
  - Every signed-in page with site chrome carries the hidden found-ring
    toast (`#quantum-cats-found`) and `quantum-cats-egg.js`. A page that
    also shows the result page's Earned toast has two, with distinct ids.
  - The unique index on user and item stores an item once when two requests
    race.
  - The result page runs `grantNew` only when
    `WardrobeUnlockStore.gradedFingerprint` changed since the last complete
    grant (`WardrobeGrantChecks`). The fingerprint must cover every input of
    `graded(for:inTestSetups:)`: the student's results, and the due date and
    concept of their assignments. A new input to the earned rules needs a
    term in the fingerprint, or the result page stops granting on it. It
    relies on result rows never being edited in place.

### Student data that classmates see

- **Features:** the leaderboard, the class composite, collaborative
  assignments, class goals.
- **Rules** (`docs/class-activities.md`; `docs/class-composite.md`):
  - Classmates see a handle and a bird, never a name.
  - Hidden is the default.
  - Names show only to staff, and never in present mode.
  - The whole composite image is for staff and the projector: a student
    reads only their own tile. Every lab's image on the leaderboard
    (`CompositeLabsPresentation`) is staff-only too, by the maintainer's
    decision (`docs/lab-groups.md`, slice 4c).
- **No guard:** no generic check finds a new page that shows student data to
  classmates. `RouteAuthorizationMatrixTests` does not cover routes outside
  `/instructor` and `/courses`. So:
  - Use `isCourseStaff` and the `AvatarStore` handles. An activity page
    starts with `ActivityRequest.resolve` and names students through
    `AvatarIdentity`. Two activity routes do not start there: the
    group-session routes authorize the caller first (`requireGroupSession`),
    and the composite spare is for students only
    (`requireOpenStudentAssignment`).
  - Add a test that asserts that a classmate's username is not on the page,
    as `LeaderboardPageTests` does.
- **Trap:** a new aggregation set the metric board flag by accident (#1745).

### What reaches GitHub

- **Rule:** nothing sends a grade, a name, an email or a student number. The
  student's login reaches the organization only in the repository name
  (`docs/github-submissions.md`, "What reaches GitHub").

### The shared outbound HTTP client: `app.http.client.configuration`

- **Owner:** `OutboundHTTPClientSetup.apply`, called once from `configure`
  before the first `app.client` use (#2765). It sets a 30 s connect timeout,
  a 60 s read timeout and the optional outbound proxy.
- **Readers:** every `app.client` and `req.client` call, and
  `app.http.client.shared`. These include the SSO token exchange, OIDC
  discovery and JWKS, BrightSpace, `GitHubTransport`, the GitHub tarball
  download, the alert webhook and the UW dates feed. Every LTI platform call
  (key set, token, AGS, NRPS) goes through `LTIHTTPTransport` on
  `app.http.client.shared`, which adds a 20 s deadline per call and a 4 MiB
  body cap (`docs/compliance/lti-audit-2026-10.md` L-4).
- **Rules:**
  - A new outbound call uses the shared client and gets the timeout. A call
    that needs a shorter limit sets `ClientRequest.timeout` itself.
  - A source that builds its own `HTTPClient` sets its own read timeout and
    is named in `OutboundHTTPClientSetupTests`. Two do:
    `SupportFileURLFetcher` and `UWScheduleFetcher`. The second needs its own
    trust root for the Schedule of Classes host, and it applies the outbound
    proxy itself.
  - A longer read timeout cannot be set per call. The read timeout equals the
    GitHub tarball download's 60 s budget, so that download cannot hit it
    first.
  - A new LTI call goes through `LTIHTTPTransport`, not `app.client`, so it
    keeps the deadline and the cap.

### The LTI tool key: `.lti-tool-key`

- **Owner:** `LTIToolKeyCache`, which creates the key on first use.
- **Readers:** `GET /lti/jwks`, the deep-link bind token, the deep-linking
  response, and the AGS and NRPS client assertion.
- **Rule:** a public route checks `LTIRoutes.hasEnabledPlatform` before it
  loads the key, so a deployment with no enabled platform never writes one
  (`docs/lti-1-3.md` compatibility rule 1; lti-audit L-7). The JWKS route and
  `POST /lti/deep-link/bind` both do. `POST /lti/deep-link` needs a stored
  ticket first, and a ticket exists only after a verified launch.

### Course archival: `isArchived`

- **Readers:**
  - `evaluateCourseWrite`. It blocks writes.
  - The course tab strip and `list_courses`.
  - `AvatarStore.courseStaff`.
  - The auto-enroll set.
- **Rule:** an archived course is read-only. It stays readable, through MCP
  too (`MCPArchivedWriteBlockTests`).

### Display order: `sort_order`

- **Objects:** `APICourseSection.sortOrder` (one sequence for each course),
  and `APIAssignment.sortOrder` with `APICourseContentItem.sortOrder` (one
  shared sequence for each course section, so a reading can sit between two
  labs).
- **Writers:**
  - Every reorder, through `Services/SortOrderRenumbering.swift` (#2713): the
    four web routes (`/instructor/sections/reorder`,
    `/instructor/section-items/reorder`, `/instructor/reorder`,
    `/instructor/content-items/reorder`) and the four MCP tools
    (`reorder_course_sections`, `reorder_section_items`,
    `reorder_assignments`, `reorder_content_items`).
  - A move into a section and a new item append after the last item
    (`nextSectionItemSortOrder` in `Services/SectionPlacement.swift`). The
    web routes and the MCP tools create, edit, move and delete content items
    and course sections through `Services/CourseContentService.swift` and
    `Services/CourseSectionService.swift` (#2769), which call it.
  - Course clone and bundle import copy it.
- **Readers:** the display comparators in
  `Routes/Web/AssignmentListDisplayHelpers.swift` (the instructor list, the
  student dashboard, the grades CSV) and the MCP list tools.
- **Rules:**
  - The role floor is `.ta` for every reorder kind, web and MCP
    (`SortOrderRenumbering.roleFloor`).
  - A reorder refuses a duplicate id, an unknown type and an id outside the
    course. A section reorder names every section of the course. A
    section-item reorder names every item of one section, assignments and
    content items together.
  - One reorder is one transaction.
- **Parallel path:** none now. Do not write `sortOrder` in a new reorder
  route or tool; call the service.

### Content item links: `APICourseContentItem.links`

- **Object:** the labelled links of a course content item. Each URL renders
  as an `href` for students.
- **Writers:**
  - The web form and the MCP tools, through
    `CourseContentService.validatedLinks` (`Services/CourseContentService.swift`).
  - Bundle import, through the same function, at the pre-save step
    (`validateBundleContentItems` in
    `Services/CourseBundleService+Import.swift`). A refused link refuses the
    whole bundle, before anything is saved.
  - Course clone copies the links of a stored item without a new check.
- **Readers:** the course item rows (`Views/CourseItemRow.swift`, through
  `Routes/Web/WebContextTypes.swift`), the bundle export
  (`Services/CourseBundleService.swift`) and the MCP content item tools.
- **Rules:**
  - One link rule: `isSafeLinkURL`, called only by `validatedLinks`. A
    change to the rule applies to the form, MCP and import together.
  - A stored link that a later, stricter rule refuses still exports, and its
    bundle is then refused on import.
- **Parallel path:** none now. Do not check a link URL in a new writer; call
  `validatedLinks`.

### The middleware chain: `bootstrapAppMiddleware`, `AsyncMiddlewareGroup`

- **Order:** the header of `Bootstrap/AppMiddleware.swift` lists it. The
  middleware above Vapor's `SessionsMiddleware` runs as one
  `AsyncMiddlewareGroup` and the middleware below it as another (#2905). Each
  session route group in `routes.swift` (`auth`, `instructor`, `admin`) runs
  its `sessionAuth`, role, nav and CSRF middleware as one group.
- **Rules:**
  - A group calls its members in the listed order, so a new middleware goes
    into the right group at the position it needs, exactly as it would have
    been registered on its own.
  - The test app does not run `bootstrapAppMiddleware`.
    `AppMiddlewareOrderTests` pins the production order from the source,
    `AsyncMiddlewareGroupTests` pins the group's order, short-circuit and
    error behaviour, and the server and browser smoke jobs run the real
    chain.
  - The session authenticator loads the user through `APIUserSessionLookup`,
    which decodes the row with the model's own `output(from:)`. The avatar
    and account routes save that user, and a save must write only the fields
    it changed. Do not replace it with a hand-built model.
  - `SecurityHeadersMiddleware`, outermost, decides response compression:
    HTML never, and JSON under 1 KB never (`smallJSONLimit`). A route that
    wants a small JSON reply compressed is overridden there.
- **Parallel paths:**
  - Two hot reads name `submissions` columns as strings, not through the
    model: `SubmissionStatusRow` (the status poll) and
    `WorkerJobClaim.hasPendingWork` (the idle runner poll). A renamed column
    fails them at run time; `SubmissionStatusRowTests` ties the row's
    columns to the model's field keys, and `PendingWorkProbeTests` runs the
    probe.
  - The per-course staff gate for a submission has one body,
    `isSubmissionStaff(_:testSetupID:on:)`. The form that takes a submission
    delegates to it.

### Browser telemetry rows: `client_diagnostics`

- **Writer:** `ClientDiagnosticsRoutes`, behind `allowedKinds` and
  `ClientDiagnosticsRateLimiter`, whose key (user, verified setup, kind,
  source, plus the kernel environment for `asset_load`) decides what a count
  means: the first event per key per hour.
- **Readers:** `get_browser_diagnostics`, the instructor dashboard's Browser
  Errors card (`InstructorCardSeries`, filtered to failure kinds), the
  editor-unrecoverable health alert (`kernel_error` / `recover_failed`), and
  the retention prune.
- **Rule:** a new kind says which readers filter it out. Non-failure kinds
  (`asset_load`, `kernel_phase`, `editor_ready`) must stay out of every
  failure count.

### The database configuration: `database_profile`, `app.databaseProfileCache`

- **Writer:** `DatabaseProfileService.record`, from the boot step in
  `bootstrapAppServices` and from an Overview render whose cached reading is
  over a minute old. First insert wins; a change is a compare-and-set update
  plus one `database.configuration_changed` audit entry in one transaction.
- **Readers:** the Overview's Database card (`AdminPage`) and the admin MCP
  tool `get_deployment_info`, which reads only the cache, never the database.
- **Rule:** a partial reading (any tracked read failed) records nothing, so a
  failed read is never logged as a change. The reading holds no password,
  host, connection URL or role name; a new field keeps that.

### A kernel's boot files: `KernelAssetList`

- **Writers:** the vendored layout: `<env>/<kernel>/kernel.json` and
  `empack_env_meta.json`, rewritten by a re-vendor.
- **Readers:** `KernelAssetList` (the cold-load probe and the dashboard's
  cache warm), the editor's `@jupyterlite/xeus-extension` worker and
  `xeus-kernel-shared.js` (which build the same URLs),
  `EditorAssetFastPathMiddleware.isImmutableKernelPackage` (which decides
  their cache policy) and `KernelEnvironments` (`importable-modules.json`).
- **Rule:** a change to the vendored layout changes all of them.
  `KernelAssetListTests` fails when a listed file is missing or a package is
  not listed.
- **Fields the browser reads in `empack_env_meta.json`:** each package's
  `depends` (`dependencyName` in `xeus-kernel-shared.js`, which splits on
  `[\s<>=!]`, so `name 1.2` and `name ==1.2` both work) and `channel` (mambajs
  matches it against the channel list; `scripts/create-kernel-prefix.py`
  keeps it the channel's own URL).
- **Rule:** a `kernel_packages/` name maps to one set of files. An archive the
  build changes gets a content-hash name; one it only normalizes keeps its
  upstream name (`scripts/check-xeus-vendored.sh` section 9).

### A kernel environment's lock: `Tools/jupyterlite/locks/*-lock.yml`

- **Writers:** `scripts/lock-kernel-envs.py`, by hand or in the re-vendor
  workflow's publish mode.
- **Readers:** `scripts/create-kernel-prefix.py` (the build installs each kernel
  from its lock), `scripts/lock-kernel-envs.py --check` (the JupyterLite job),
  and the re-vendor workflow's pull request run, which fails when the committed
  kernels are not what the locks build.
- **Rule:** an environment file, its lock and the vendored packages agree. Edit
  the environment file, lock it again, then re-vendor; each step without the
  next fails a check.

### The cache-warm marker: `ck-kernel-warm:<env>`

- **Writer:** `kernel-prewarm.js`, through `kernel-asset-telemetry.js`, after
  every file of one kernel arrived.
- **Reader:** the same script, to skip a kernel warmed at its current version
  in the last 7 days.
- **Rule:** it records "warmed", not "still cached". Nothing else may read it
  as a cache state.

### The editor iframe's diagnostics messages: `kernel-diag`

- **Writer:** `jl-kernel-diagnostics.js` inside the editor iframe.
- **Reader:** `handleKernelDiagMessage` in `notebook.js`. It forwards
  `kernel_phase` and `kernel_error`, acts on `kernel_idle`, `exec_hang` and
  `wasm_crash`, and keeps `shell_assets` for the `asset_load` breadcrumb
  without forwarding it.
- **Rule:** a kind that is not forwarded returns before the forwarding cap,
  so it cannot use up the page's breadcrumb budget.

### Browser isolation and the CSP

- **Rules:**
  - Every worker that the notebook page starts is in
    `NotebookAssetIsolationMiddleware.isolatedWorkerScripts`. The list comes
    from `AssignmentLanguage.allCases` (`IsolatedWorkerScriptDriftTests`;
    #1274). A new language adds a grading worker. Its auto-compute is an
    entry in `Public/eval-worker.js`, which the editor pages start and which
    is not isolated (`EvalWorkerLanguageTableTests`; #2721).
  - The CSP permits no inline script (#1516;
    `ContentSecurityPolicyInlineScriptTests`).

### The deploy state folder: `status.json`, `pending-notes.json`, `prerelease-notes.json`, `requests/`

- **Writers:** the host deploy daemon (`deploy/chickadee-deployer.sh`) writes
  `status.json` (with `prereleaseVersion` on the `releases` channel),
  `history.jsonl`, `pending-notes.json`, `prerelease-notes.json`, `mode`,
  `paused` and `approved`. Only the host writes `channel`. The admin Deployment page (`AdminRoutes+Deployment.swift`,
  `DeployStateFolder.write`) writes one file per request into `requests/`,
  the only path the app may write (`bluegreen-deploy.sh` mounts it read-write
  over the read-only `/deploy-state`). A host operator writes
  `command.json`.
- **Readers:** the daemon reads `requests/` and `command.json` each poll. The
  app reads `status.json` in three places: `DeployStateFolder` (the
  Deployment page), `GetDeployStatusTool` (MCP `get_deploy_status`) and
  `DeployerHealthRule` (the `deployerUnhealthy` alert, which does not fire on
  `paused` or `pending_approval`). `GetDeployHistoryTool` and the page read
  `history.jsonl`.
- **Parallel paths:** two Swift decoders of `status.json`: `DeployStatusFile`
  (the page and `GetDeployStatusTool`) and `DeployerStatus` (the alert).
  A field the daemon adds or renames goes in each that needs it; every field
  stays optional, because an older daemon writes fewer.
- **Rules:**
  - The app only asks. The daemon accepts approve-the-held-release (or the
    offered pre-release), mode, pause and resume, and refuses everything else, rollback included
    (`docs/release-gate.md`; `scripts/test-chickadee-deployer.sh`). No
    route or MCP tool may write anywhere else in the folder.
  - The mode's raw values (`DeployMode`) and the daemon's `valid_mode` are
    the same three strings.
  - The release channel is host-only. The request reader refuses a
    `channel` request, and the page shows the channel without a control, so
    nothing in the app can point production at pre-releases.
  - The approval names a version, and the daemon accepts it only for the
    release it holds or the pre-release it offers, so a newer release is
    held anew. An approved rc whose image is not deployable after
    `WAIT_STUCK_AFTER_SECS` loses its approval (`approve expired` in the
    history), so it cannot hold the release path.
  - On the `releases` channel no mode deploys a pre-release: only an
    approval of the offered one does. While production runs an approved rc,
    the next release of that minor counts as a minor (`after_running_prerelease`,
    which `is_gated`, `bump_kind` and so `pick_fallback_release` all use). On
    `prereleases` that rule does not apply, or the dev server would stall.

### The version string: `ChickadeeVersion.current` and `v*` tags

- **Writers:** `scripts/assemble-release.sh` (a patch or a hand-cut minor, on
  `main`), and `auto-release.yml` for a pre-release, which stamps
  `0.X.0-rc.N` on a commit reached only by its tag (`docs/release-gate.md`).
- **Readers:** `/health` (the deployer checks it after a deploy), the admin
  banner, the `?v=` asset cache key, `LiveBoardETag`, alert text, the bundle
  manifest's `chickadeeVersion`, `get_server_info`, and the runner's
  advertised version, compared by `VersionComparator` in the runner gates and
  the version skew alert.
- **Rules:**
  - `VersionComparator` reads only the leading `X.Y.Z`, so an rc and its final
    release compare equal on the server. Only the deployer orders rcs
    (`version_key`).
  - Every workflow that reacts to a `v*` tag (`docker-build.yml`,
    `runner-arm64-image.yml`, `release.yml`) treats a `-rc.` tag as a
    pre-release: never `:latest`, never the latest release.

### The student contract: `scripts/contract-paths.txt`

- **Writers:** a pull request that edits the list. The `minor-release` label
  that goes with it is set by the author, by `revendor-kernels.yml`, and by
  `dependabot-auto.yml` (only on a Dependabot pull request).
- **Readers:** `scripts/contract-changes.sh`, run by the `contract-change`
  check (`.github/workflows/contract-change.yml`), the release gate in
  `auto-release.yml`, and `dependabot-auto.yml`. The label is read by
  `contract-change.yml` (as the author's consent), `dependabot-auto.yml` and
  `dependency-health.yml` (which leaves a labelled pull request alone), and by
  the steward, which never merges one (`Tools/maintenance/README.md`).
- **Rule:** a path joins the list when a change to it would break a student
  who has the old version open or cached. While a commit that touched a
  listed path is on `main` after the last release tag, auto-release cuts no
  release, so the labelled pull requests merge together just before a minor
  is cut by hand (`docs/release-gate.md`).

---

## Checks that already guard an intersection

These tests fail when a change breaks an intersection. The review agent does
not repeat them. But a change that makes one of them weaker is a finding.

| Intersection | Test |
|---|---|
| A web route under `/instructor` or `/courses` with no minimum role | `RouteAuthorizationMatrixTests` |
| A write route under `/instructor` with no path parameter and no minimum role | `InstructorParameterlessRouteFloorTests` |
| A new MCP tool with no course authorization | `MCPAuthorizationCoverageTests` |
| An MCP tool that reads student data outside the boundary | `MCPStudentDataWallTests` |
| An MCP write to an AI-feedback gate | `MCPAIFeedbackGateTests` |
| A missing grant or RLS policy for the MCP role | `MCPLeastPrivilegeGrantSyncTests` |
| An MCP write to an archived course | `MCPArchivedWriteBlockTests` |
| A grade push outside `requestGradePush` | `GradePushCoverageTests` |
| The native and browser graders interpret output differently | `OutputContractTests`, `output-contract.test.mjs` |
| A new user column with no foreign key | `UserReferenceScanTests` |
| Rows that course deletion does not remove | `StudentWorkDeletionCoverageTests` |
| A reorder with its own role floor or rules | `SortOrderRenumberingTests`, `ReorderSurfaceRulesTests`, `SectionItemFullListTests` |
| A notebook worker that is not in the isolation list | `IsolatedWorkerScriptDriftTests` |
| An outbound HTTP call that bypasses the shared client timeout | `OutboundHTTPClientSetupTests` |

---

## Gaps found while mapping

The research for this map found these differences between the code and the
rules above. They are listed here so that the review agent does not report
them on every pull request. Each one has an issue that holds its decision.
When an issue is closed, remove its item and correct the section above.

1. **Course achievements in a clone, a bundle and after a deletion
   (`docs/achievement-rewards.md`, S8).** `CourseCloneService.clone` and the
   course bundle do not carry `courses.achievements` yet, so a new term
   starts with none. A course achievement names course sections and
   assignments by id, and only a save checks them, so deleting a section or
   an assignment leaves a rule that counts a smaller set. Slice S8 carries
   the list and remaps the targets.
