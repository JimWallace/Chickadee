# Lab Groups and In-Lab Sessions

Reference for student groups inside a course, made for the lab room: a section
of about 25 students, one TA, one projector, one time slot. Every class
activity that Chickadee has (docs/class-activities.md,
docs/class-composite.md, docs/collaborative-class-assignments.md) can run once
per lab group, in that group's room, on that group's clock, with that group's
board on the projector. Grades, deadlines and roster scoping are not part of
this feature. They are listed at the end as things the same model can carry
later.

Read **The model** and **Decisions** before you touch code. An assignment with
no groups runs on the course-wide code path.

## Status

Shipped. Lab groups cover group sets, groups and memberships, with three
sources: the Groups tab, a CSV import and the LEARN sync (Sections or a group
category). Each
per-group activity runs in a session per (activity, group), and a student
joins it with a join code that changes every 30 seconds. The leaderboard, the
hill, the round robin, the tournament, the composite and its spares, and the
class goals all run per lab group. Per-group deadlines, a TA's filtered roster
and a `team` kind are not planned (see "Deferred").

Slice numbers in code comments. Code and test comments cite "docs/lab-groups.md,
slice N". This table gives the section that describes each slice now.

| Slice | What it built | Section now |
|---|---|---|
| 1 | Group sets, groups, memberships, the Groups tab, the CSV import | Groups |
| 2 | Sessions, the submission gate, join codes, presence | Sessions; Presence |
| 3a | The leaderboard per group, the kind rule | Which kinds run per group; The leaderboard per group |
| 3b | The hill per group | The hill per group |
| 3c | The round robin per group | The round robin per group |
| 3d | The tournament per group | The tournament per group |
| 4a | The composite per group | The composite per group |
| 4b | Spares per group | Spares per group |
| 4c | Every lab's image | Every lab's image |
| 5a | Lab goals, the bonus | Lab goals |
| 5b | Lab goals for items | Lab goals: the items |
| 5c | Lab goals for the corpus | Lab goals: the corpus |
| 6a | The LEARN Sections sync | The LEARN sync |
| 6b | The source picker on the Groups tab | The source picker |
| 6c | Pending students' LEARN labs, the lab rosters | Pending students |
| 6d | Lab meeting times from UW's Schedule of Classes | Lab times |

## The problem

A course runs its labs in nine sections. Each section meets at a different
time, in its own room, with its own TA. Without groups, every class activity
is course-wide:

- The live-session window (`activity.window`) is one pair of instants on the
  assignment. Nine labs cannot each have their fifty minutes.
- The leaderboard, the standings and the hill rank the whole course. A
  student in the Tuesday lab competes against people who played on Thursday.
- A round robin plays every classmate in the course. For 225 students that is
  224 matches per submission. In a lab of 25 it is 24.
- A tournament snapshots the whole course's entrants. A bracket of 225 does
  not fit a lab. A bracket of 25 is five rounds.
- The composite deals slots across the course. The first lab fills the first
  48 slots and the second lab starts a second round on the same image. Each
  lab should make its own image.
- A class goal counts the course roster. "Your lab found all 15 bugs" is a
  better goal in the room than "the course found 12 of 15".
- The present page is one board for one course. A TA cannot project "Lab 103".

LEARN knows the lab sections. Reading them is useful but not sufficient: LTI
sends no groups, and a student who comes to
the wrong lab this week still has to play in the room they are in. So the room
itself can make and fill a group.

## The course-wide pieces

These are the pieces that an activity with no groups uses. The per-group forms
are in "The model".

| Piece | Where | What it does |
|---|---|---|
| The activity block | `TestProperties.activity` (`Sources/Core/ClassActivity.swift`) | `kind`, `leaderboardVisibility`, `opponentFile`, `window`, `composite`, `runsPerGroup`. |
| The window gate | `requireOpenStudentAssignment(gate: .submission)` | Refuses a submission outside `activity.window`. Staff are never gated. |
| The ranking rows | `leaderboard_entries`, `activity_standings`, `activity_champions`, `match_results`, `tournament_runs`, `composite_slots` | Keyed by assignment and student. Unique on (assignment, student). The hill is unique on the assignment alone, and the composite's slots on (assignment, round, slot) too. |
| The opponents | `JobOpponentSelection.jobOpponentSet` / `jobOpponents` | Every classmate's latest submission in the course. |
| The present page | `GET /testsetups/:id/leaderboard?present=1`, `LeaderboardPresentPage` | One board per assignment, polled by the projector. |
| The arena | `WebRoutes+TournamentArena.swift` | Plays a browser-graded tournament in the presenter's browser. |

The ranking rows are all materialised at ingest (`recordLeaderboardEntry`,
`recordClassItemCoverage` and their siblings, wired at both ingest paths).
Groups use the same pattern: a row learns its group when it is written.

## The model

Three concepts.

- **Group.** A named set of students in a course, inside a **group set** that
  mirrors a LEARN group category or the LEARN Sections ("Lab sections"). A
  student is in at most one group per set. A TA can be a member too; that is
  how the present page knows which group is theirs.
- **Session.** One group running one activity: a row per (assignment, group)
  with `opened_at`, `closed_at`, `opened_by` and a short **join code**. The
  session is the clock. The TA starts it from the present page when the room
  is ready and ends it when the lab ends. It can be reopened.
- **Participant.** A student who played in a session: a student who entered
  the session's join code. A participant's results are attributed to that
  session's group, whatever group LEARN says they are in.

The activity block has one field for this, `runsPerGroup` (nil = false =
course-wide behaviour on every branch). When it is true for an assignment:

- A student submits only after they join a session by code (see "Presence").
  Their session is the open session they most recently joined by code.
- Every ranking row written at ingest carries the student's `group_id`.
- Every board, bracket, hill, matrix and composite is read per group.
- The present page takes a group and shows that group's board, clock and join
  code.

When it is false, nothing reads a group, and the manifest window is the clock.

```text
course_group_sets
  id, course_id, name, source (manual | learnGroups | learnSections),
  external_id, created_at, last_synced_at

course_groups
  id, set_id, name, external_id, sort_order, removed_at
  UNIQUE(set_id, external_id) where external_id is not null

course_group_memberships
  id, set_id, group_id, user_id, created_at
  UNIQUE(set_id, user_id)

activity_sessions
  id, assignment_id, group_id, code_secret, opened_at, closed_at, opened_by,
  presenter_network
  UNIQUE(assignment_id, group_id)

activity_session_attendance
  id, session_id, user_id, joined_at, removed_at, placed_in_group,
  join_network
  UNIQUE(session_id, user_id)
```

Each ranking table has a per-group form:

- The leaderboard has a twin table, `group_leaderboard_entries`, keyed
  (assignment, group, student). A column under the existing (assignment,
  student) key would strand a student who moves labs.
- The hill has a twin table, `group_activity_champions`, keyed (assignment,
  group).
- `activity_standings` has a nullable `group_id` under its (assignment,
  student) key. A standings row is the student's latest submission, never a
  best, so a student who moves labs moves with it.
- `tournament_runs` has a nullable `group_id`. A run is one lab's, and its
  slots and matches follow the run.
- The composite's slots have a twin table, `group_composite_slots`, keyed
  (assignment, group, round, slot), because SQLite, still supported then,
  could not drop the unique key that `composite_slots` holds on (assignment,
  round, slot).
  `composite_contributions` has a nullable `group_id` under its (assignment,
  student) key, because a student holds one slot per assignment.
- The spares have a twin table, `group_composite_spares`, for the same reason
  as the slots.
- The class goals have twin tables, `group_achievement_results` and
  `group_class_item_coverage`. `class_coverage_runs` has a nullable
  `group_id`.

A nil `group_id` means course-wide.

## Decisions

Code comments cite these as "decision N".

1. **The word is "group".** LEARN calls them groups. "Section" is taken twice
   in Chickadee (a course section groups assignments, a suite section groups
   tests) and "cohort" names the dataset seed. A page may say "lab group".
2. **The session is a row, not a manifest field.** The manifest's
   `activity.window` is authored content: two ISO strings set before the day.
   A session is operational: a TA presses Start at 14:05 because the room is
   ready. Content is versioned, exported in a course bundle and authored by
   MCP. A session is none of those. Keeping them apart is the same reason the
   window is not the deadline (docs/class-activities.md, slice 8).
3. **Membership decides the room; attendance decides who plays.** A member
   of a group joins only that group's session (maintainer decision 4). A TA
   moves a student who goes to another lab on the Groups tab. A student with
   no group who joins a session becomes a member of that group: the manual
   source that needs no form. Only attendance counts: a member who has not
   typed the code does not play.
4. **The group is written at ingest and never recomputed.** A ranking row
   carries the group it was played in. A student who moves groups later keeps
   their place in the room they played in. This is the house pattern (every
   accumulator is materialised at ingest, docs/class-activities.md decision
   7), and it is why the ranking pages need no join on memberships.
5. **No unique key changes.** `activity_champions` is unique on the
   assignment alone. One hill per group needs (assignment, group), so the hill
   uses a twin table, `group_activity_champions`, and the key stays as it is.
   A nullable group under a unique key admits two course-wide rows on
   Postgres, and the migrations stay additive.
6. **Opponents come from the group.** A round robin plays the group's
   classmates. The hill's champion is the group's champion. A tournament's
   entrants are the group's participants. The bundled bot still stands in
   when a group has nobody yet.
7. **Each group makes its own composite.** Slots are dealt per (assignment,
   group, round, slot). A 6 × 8 starter grid suits a lab of 25 with spares
   for the fast students. The staff leaderboard shows every group's image
   side by side, which is the end-of-term artefact.
8. **A group goal is the same goal, counted per group.** Each lab's goal is
   counted over the students whose lab it is, and each of them earns that
   lab's bonus (the maintainer's decision). A student's lab is the group of
   the session they joined last, else the group they are a member of
   (`LabGoalGroups`), so a student counts in one lab only. The sweep stays
   blob-free and writes one snapshot per lab.
9. **Staff are never gated and may run any group's session.** A TA assigned
   to a group gets that group's present page by default. Any staff member can
   open any group's board, because the instructor walks between rooms.
10. **Each group set has one source, and a synced set is read-only in the
    UI.** `manual`, `learnGroups` (a D2L group category) or `learnSections`
    (D2L Sections). The join code adds members to a manual set only; on a
    synced set it records attendance and leaves membership to LEARN.
11. **Groups never cross the MCP wall.** Membership and attendance are
    student data. No MCP tool reads or writes a set, a group, a session or an
    attendance row (`Sources/APIServer/MCP/CLAUDE.md`). `set_activity` may
    set `runsPerGroup`, because that is content. The five tables are on the
    "never touched" list in `docs/compliance/data-flow-inventory.md`.
12. **Grades do not change, except the class-goal bonus.** A submission's
    grade, its LEARN push and the assignment's deadline read nothing here,
    with one exception the maintainer chose: on an activity that runs per
    lab group, the class-goal bonus is the student's lab's (decision 8).
    Only ranking, aggregation, the live clock and that bonus are per group.

## Maintainer decisions

Code comments cite these as "maintainer decision N". The maintainer set them
on 2026-10-18.

1. **The board freezes when the session closes.** A session is time-limited
   to the lab's own slot. A submission after the close still grades, because
   the assignment is still open, but it does not rank, move the hill, enter
   a bracket or take a slot. The ingest writers check the session before
   they write a ranking row. This is the one place a session changes what a
   result does, and it is deliberate.
2. **The lab groups are registrar-assigned.** The decision of 2026-10-18 said
   they arrive in LEARN as D2L Sections. They do not: the HLTH 230 W27 shell
   (2026-12-01) carries them as a **QUEST group category**,
   `HLTH230_<instructor>_1271_LAB`, one group per lab
   (`1271-HLTH.230.101.1.LAB`). So the Groups tab offers both: the Sections
   (`fetchSections`) and each group category (`fetchGroups`), chosen in the
   source picker.
3. **A student who has not joined by code cannot submit** when the activity
   runs per group. This includes a member of the group. The refusal shows the
   join prompt. An unattributed result would rank nowhere, and the room is
   where the activity happens.
4. **A member joins only their own group's session.** The registrar assigns
   the labs, so membership is reliable, and a door into every lab weakens
   presence. A student in no group may still join any session. A TA moves a
   student who goes to another lab on the Groups tab. A synced set cannot be
   edited there, so for a synced set the move comes from LEARN. A student
   moved to another lab cannot type the old lab's code again. A student in no
   group whose first join was in the wrong lab is a member of that lab now: a
   TA presses Remove on that session, which undoes the placement, or moves
   them on the Groups tab.
5. **A student who joined still submits after the close.** The result
   grades and does not rank, as maintainer decision 1 says. Only a student
   who never joined, or whom staff removed, is refused.
6. **The staff submission count is the student's total** for the activity,
   not per group. Only a student who played in two labs shows a
   difference, and a per-group count needs the session of each submission.

Because each session is the lab's assigned slot, a session may later take a
planned open and close from the timetable, so a TA does not have to press
Start. The row already has the two instants; a planned session is one that is
written before the day. The TA's Start and End still win.

## What changes on each surface

| Surface | Course-wide | With `runsPerGroup` |
|---|---|---|
| Submission gate | `activity.window` | A session of the activity that the student joined by code. No join: refused, with the join prompt. |
| Leaderboard | One board, course-wide | One board per group. `?group=` on the page; a student lands on their own. |
| King of the hill | One champion per assignment | One champion per group; the job stages the group's champion. |
| Round robin | Every classmate in the course | Every participant in the session. |
| Tournament | One run per assignment, started from the present page | One run per (assignment, group), started from the submissions page with a lab group. The arena plays every running bracket. |
| Composite | One image, slots dealt course-wide | One image per group; every ended lab's image side by side on the staff leaderboard. |
| Class goal | The course roster | The students whose lab it is; each earns their own lab's bonus. |
| Present page | One board | A group picker for staff; the TA's own group by default; the join code and the session clock on the board. |
| Students with no group | n/a | See the join prompt and the code's entry field on the assignment page. |

## Where the groups come from

| Source | When it fills a group | State |
|---|---|---|
| The join code on the projector | During the session, by the students in the room | Needs nothing outside Chickadee. Manual sets only. |
| A CSV of `username,group` | Before the term, by the instructor; also the LEARN Groups export (group name, username, org-defined ID) | Manual sets only. |
| The Groups tab | Any time, by an instructor | Manual sets only. |
| A D2L group category through Valence | Every ten minutes | **The UW source**: Quest makes a group category with one group per lab. `fetchGroups`, a `learnGroups` set whose external ID is the category, chosen in the Groups tab's source picker. |
| D2L Sections through Valence | Every ten minutes | For a course whose labs are LEARN Sections. `fetchSections`, a `learnSections` set, chosen in the source picker. |
| LTI 1.3 | never | NRPS sends no group per member. D2L lists AGS, NRPS and Deep Linking as its LTI Advantage services, not the Course Groups Service. |

## How each part works

Code comments cite these parts by slice number. The table in "Status" maps
each slice to its section.

### Groups

- The migration `CreateCourseGroups` makes the three tables. A membership
  carries its set as well as its group, so the unique key (set, user) keeps a
  person in at most one group of a set in the database itself, not only in the
  app.
- `CourseGroupStore` holds every read and write: the sets of a course, the
  groups of a set, each member's group, `setMembership` (one move),
  `replaceMemberships` (the import, and the LEARN sync), `removeGroup` and
  `importRoster`. A hand write to a synced set is refused
  (`CourseGroupError.setNotEditable`). A removed group keeps its row and loses
  its members. A membership of a student who later leaves the course stays,
  and every count reads enrolled students only.
- `GroupRosterCSV` reads two shapes: `username,group` with no header, or a
  header that names a username column and a group column among others (the
  LEARN Groups export). A student in two groups refuses the whole file. The
  import replaces every membership of the set, makes the groups the file
  names, and lists the usernames that match no student of the course.
- The instructor **Groups** tab (`/instructor/groups`): make the set, add or
  remove a group, import a file, choose the source. Course staff read it.
  Every write is floored at `.instructor` on the set's own course, and refused
  in an archived course. No group route takes a path parameter, so
  `RouteAuthorizationMatrixTests` does not walk them; `GroupsRoutesTests` and
  `GroupSourceRoutesTests` are their authorization check.
- The Students tab has a sortable Group column when the course has a set: a
  select per student for an instructor, the group's name for a TA. The Filter
  box matches it. A pending row shows its LEARN lab, muted ("Pending
  students").
- Each group's count on the Groups tab opens its roster: enrolled members by
  name and username (and student number, for an instructor; a TA does not see
  it), then pending students, marked. A manual set lists members only. Staff
  read it; it is part of the tab, so it takes no route of its own.
- Each change is audited as `enrollment.groups_changed` and shows on the
  course's Activity tab.
- A student's personal data export lists their group in each set.

### Sessions

- `ClassActivity.runsPerGroup` (Core). It is encoded only when true, so a
  block that does not run per group keeps its bytes, and every `with…`
  rebuild keeps it. `withRunsPerGroup` sets it.
- `ActivityAuthoring` refuses it in a course with no group set, and beside a
  session window (each group's session replaces the window as the clock). It
  reads the group sets on the owner pool, because the least-privilege MCP role
  cannot.
- The edit page's session form has a "Run once per lab group" checkbox
  (`POST /instructor/:assignmentID/activity/window`). The form sends the whole
  session state, so an unticked box turns the flag off. `set_activity` takes
  and reports `runsPerGroup`, and keeps the stored value when the field is
  absent. `get_assignment` reports it.
- `CreateActivitySessions` makes `activity_sessions` (unique on assignment and
  group, with a code secret) and `activity_session_attendance` (unique on
  session and student, with `removed_at`). `ActivitySessionStore` starts, ends
  and reopens a session, joins by code, and answers which session a student
  plays in now: the open session they most recently joined by code, or none.
  Membership alone is not enough (see "Presence"). A join from before the
  session's latest start does not count. Start on an open session changes
  nothing. A reopen keeps the row and draws a new code secret. Sessions use
  the course's first group set; a start that names a group of another set is a
  404.
- Joining records attendance, or moves its time to now on a join that moves
  the student from another session. Typing the code of the session the
  student already plays in changes nothing, so a submission made before it
  still ranks when it is graded.
- A student in no group of a manual set becomes a member of the session's
  group. A member of another group is refused ("This session is for Lab 103.
  You are in Lab 101.", maintainer decision 4).
- A removed group's session refuses a join. So does a session of an activity
  that no longer runs per group, or of an archived course. An ended session
  shows no code to type. Removing a group ends its open sessions. Turning
  `runsPerGroup` off (the edit page, `set_activity` or a version restore) also
  ends them, so turning it on again never brings back an earlier lab's code.
- A clone and a bundle import clear `runsPerGroup`, because neither copies
  group sets: with no group there is no session, and every student would be
  refused while staff see nothing wrong (the #2189 trap).
- `requireOpenStudentAssignment(gate: .submission)` reads the student's
  sessions when the activity runs per group. It refuses only a student who
  never joined one of the activity's sessions, or whom staff removed
  (`ActivitySessionStore.hasJoined`). The refusal
  (`AssignmentSubmissionGateError.notInGroupSession`) sends the student to
  `/join`. After the session a student joined closes, their submission grades
  and does not rank (maintainer decision 1). A member of a group who missed
  their lab stays refused. Staff are never gated, and reading is not gated.
- The gate covers the web submission doors. The JSON door,
  `POST /api/v1/submissions`, checks enrollment only, so it skips the session
  gate and the window gate. That gap is older than groups and is not closed.
- The present page has `PresentSessionControls` (the group select, Start,
  End or Reopen, and "Who joined", in the presenter's corner) and, while the
  session is open, `PresentJoinCode` above the board: the address, the code,
  the seconds until it changes and how many joined. The join box is its own
  polled region (`?fragment=join`, every two seconds), outside the board's.
  The controls are in the presenter's toolbar, which full screen hides, so
  the presenter leaves full screen to end the session. The code stays on the
  wall in full screen.
- `POST /testsetups/:testSetupID/sessions/start`, `/end` and `/remove` are
  floored at `.ta` on the activity's course, in a course that is not
  archived. `GET .../sessions/attendance` is floored at `.ta` and reads an
  archived course too. The caller is authorized before the activity is read.
  Each start, end and removal is audited as `activity_group_session.changed`
  and shows on the course's Activity tab.
- `GET /join` and `POST /join` (`JoinSessionPage`) take a code and send the
  student to the assignment's vanity path.
- A student's personal data export lists the sessions they joined.

### Presence

The goal is best effort, not proof: a student who is not in the room needs a
friend in the room who relays each code as it changes, and staff can see it.
The maintainer chose best effort on 2026-10-18.

- **Every student types the code.** Membership decides which group a student
  in no group joins. It does not let a student submit. A member of the
  session's own group joins too.
- **The code changes every 30 seconds** (`ActivitySessionCode`), so a code
  works for 30 to 60 seconds. The session keeps a random secret, and the code
  for a 30-second step is an HMAC of the step under it, so nothing is written
  when the code changes. A join takes the current code and the one before it,
  so a student who is typing when it changes is not refused. `/join` matches
  the code against every open session. Two open sessions showing one code at
  once is a chance of a few in ten million, and the student then types the
  next code.
- **Staff see who joined.** "Who joined" on the present page opens
  `SessionAttendancePage` in a new tab, because it shows names and the
  present page is on the projector. The projector shows only the count. A
  presenter whose screen is mirrored to the projector opens it on another
  device.
- **Remove.** Remove asks first, then takes a student out of the current run:
  they stop playing and cannot join again until the session starts again. If
  their join had placed them in the group (they were in no group of a manual
  set), Remove takes them out of the group too. A join that races a Remove
  does not undo it. A student's data export lists a removal with its time.
  What Remove also deletes in each activity is in the parts below.
- **Wrong codes are limited.** About ten wrong codes in ten minutes stop a
  student's joins until the oldest leaves the window (the check and the
  write are separate, so a burst of parallel requests can pass a few more).
  The failures are rows in `login_attempts` (scope `join_failure`, keyed by
  user id), which the login attempt sweep removes after an hour.
- **The network flag.** Every student is on eduroam, so the network part
  of the address is a signal. Chickadee stores the network part only
  (`ClientNetwork.prefix`: a /24 for IPv4, a /64 for IPv6), never the full
  address: the presenter's on Start and on each refresh of the join box
  (`presenter_network`, only for the staff member who started the session),
  and each student's on each join (`join_network`). The address is the last
  `X-Forwarded-For` entry, the one the deployment's nginx appends, because
  the first entry is the client's to choose. The room's networks are the
  presenter's, the one that most joins came from, and any that at least a
  fifth of the joins came from (`SessionNetworkCheck`). So a TA on a wired
  lab network does not flag a room on eduroam, and on dual-stack Wi-Fi the
  IPv4 and IPv6 halves of one room are both the room. "Who joined" marks a
  join from any other network "Other network" for staff to check. It is a
  flag, never a refusal: campus Wi-Fi may share one pool across buildings,
  and the university VPN gives a campus address off campus, so a wrong
  refusal would lock out an honest student. An unknown network is never
  flagged. The student's data export lists the network of each join. Open
  question for after the first labs: whether one lab's joins share a network
  every time, which would make an optional refusal per course safe.

### Which kinds run per group

- `ActivityKind.canRunPerGroup` (Core) is the one rule. Every kind can run per
  group except the union: the leaderboard kinds (Best metric, Beat the
  instructor, Beat the champion), the round robin, the tournament and the
  class composite.
- `ActivityAuthoring` refuses the flag on any other kind
  (`runsPerGroupKindMessage`). The edit page shows the checkbox only for these
  kinds, and `set_activity` keeps a stored flag only for them.
- `ClassActivity.isPerGroup` (the flag and the kind rule) is what every reader
  reads: the gate, the session routes, the present panel, the boards and
  ingest. So a per-group flag on a kind that cannot run per group reads as
  course-wide everywhere at once, and its students are not asked for a code
  that ranks nowhere.

### The leaderboard per group

- `group_leaderboard_entries` (`CreateGroupLeaderboardEntries`): one best
  row per (assignment, group, student), the per-group twin of
  `leaderboard_entries`. It is a second table, not a column, so a student who
  plays in two labs ranks in each, and a course-wide row from before the
  activity ran per group blocks nothing.
- `recordLeaderboardEntry` writes a per-group activity's result under the
  group of the session the student had joined when they submitted
  (`ActivitySessionStore.sessionAtSubmission`: by the submission's own time,
  and only a join made before it, so a grading delay costs no student their
  place). A submission made with no such session open grades and does not
  rank (maintainer decision 1). A retest after the session restarted finds no
  session and leaves the board as it was.
- The `highestMetric` class record stays course-wide.
- `buildLeaderboard` takes a group. `LeaderboardGroupScope` picks it. Staff
  choose with `LeaderboardGroupControl` (`LabGroupSelect`, `?group=`,
  landing on their own group). A student reads the group whose session they
  last joined, else one they ranked in, else the one they are a member of,
  and a student's `?group=` is ignored. A student in no group has no board
  and a note that sends them to `/join`. The page refreshes while the shown
  group's session is open. The staff "not ranked" count is the group's
  members.
- The present page projects the selected group's board. Its refresh and the
  leaderboard's Present link keep the group.
- The staff board's submission count is the student's total for the
  activity, not per group (maintainer decision 6).

### The hill per group

- `group_activity_champions` (`CreateGroupActivityChampions`): one row per
  (assignment, group), the per-group twin of `activity_champions`. `Hill`
  (`Services/Hill.swift`) names the hill a match plays for: the
  assignment's, or the group of the session the student had joined when
  they submitted (`Hill.of`, through `sessionAtSubmission`). The rules of
  the hill live once, in `recordActivityMatch`; only the row that holds the
  hill differs (`HillHolder`).
- At claim, `chooseOpponent` stages the champion of the student's group. A
  submission made with no session open plays the bot, or nobody, and its
  result moves no hill (maintainer decision 1). The result path resolves the
  same hill from the same submission, so the champion check reads the row the
  claim read.
- The champion class record is not awarded for a per-group hill: a record
  has one holder, and the activity has a hill in every lab. So the
  authoring door seeds no champion record on a per-group hill, and removes
  a seeded one when the flag goes on (an instructor-authored one stays). The
  `highestMetric` record stays course-wide.
- Remove on "Who joined" forgets the removed student's rankings in that
  group: the hill when they hold it, their group leaderboard row and their
  standing. So no challenger plays a student who was not in the room, and no
  board shows them. A result that lands after its student was removed finds
  no session and moves no hill.
- The two hill tables are independent. Turning the flag on leaves the
  course-wide champion in place, and turning it off leaves each group's.
  The hill that `Hill.of` picks is the only one read, and turning the flag
  back brings the earlier hill back.
- The leaderboard page and the present page show the champion of the group
  they show (`buildChampionPresentation(groupID:)`). A student in no group
  sees no hill. The metric board under the hill is the per-group leaderboard.

### The round robin per group

- `chooseClassmates` plays the students in the session the challenger
  submitted in: that run's attendance, removed students left out, each
  with their latest complete submission. A submission made with no session
  open plays only the bot, or nobody.
- `activity_standings.group_id` (`AddActivityStandingGroup`, since folded into
  `CreateActivityStandings`): the group of
  the session the row's submission was made in. A standings row stays the
  student's latest submission, so it moves with a student who plays in
  another lab. A result that lands with no session open grades and leaves
  the student's standing as it was.
- `rankedStandings` and `buildStandingsBoard` take a group. The leaderboard
  page and the present page show the group they show, and a student in no
  group sees no standings. A student's `standing` badge signal is their
  place on the board the page shows: in the group of their own row while
  the activity runs per group, among the class rows otherwise.
- The standings-leader class record is not awarded for a per-group round
  robin, as with the hill: every lab has a leader. So `setActivity` seeds
  none on a per-group round robin, and removes a seeded one when the flag
  goes on.
- A retest of a standing's own submission that finds no session (after a
  reopen, or after a Remove) deletes that standing: the retest voided the
  matches it counted.
- Known limits, accepted: an opponent's latest submission may have been
  made in another lab or after a session, because "latest" is the one
  definition the union and the tournaments share. A standings row written
  before the activity ran per group has no group: it is in no lab's
  standings, and that student's `standing` signal ranks them among the
  other rows with no group until they play in a session. Turning the flag
  off leaves each row's group on it, and the class standings read only rows
  with no group, so a lab's row leaves the class board, the badge signal
  and the standings-leader record until that student submits again.

### The tournament per group

- `tournament_runs.group_id` (`AddTournamentRunGroup`, since folded into
  `CreateTournamentRuns`). For an activity
  that runs per group, `startTournament` takes a group: its entrants are the
  students who joined the group's session (the latest run, removed students
  left out), each with their latest complete submission, seeded in
  submission order. It refuses with no group (`noGroupChosen`), a group
  that never started its session (`noSession`) and fewer than two entrants.
- A new run supersedes only its own group's run in progress, so two labs
  play at once. `latestTournament` takes a group; with none it reads only
  whole-class runs.
- Slots, matches, the claim and the result need no group: each resolves
  through the run.
- The projector arena plays the matches of every running run of the
  assignment, so any presenter's browser can play any lab's match. A match
  is decided by the code, not by the room.
- The leaderboard page and the present page show the bracket of the group
  they show. A student in no group sees none. The present page projects no
  bracket for a per-group tournament with no group chosen.
- The run control on the submissions page takes a lab group for a per-group
  activity. MCP `run_tournament` refuses one (decision 11: choosing a group
  is choosing students).
- A lab's winner holds no class record, as with the hill and the round
  robin, and `setActivity` seeds none on a per-group tournament.
- Every write that changes the scope (`setActivity`, the MCP version
  restore) supersedes the running runs of the other scope
  (`supersedeRunningTournaments`), so no run plays on where no page shows
  it.
- Known limit, accepted: a run's entrants are frozen at its start, so a
  student whom staff remove afterwards stays in that bracket.

### The composite per group

- `group_composite_slots` (`CreateGroupCompositeSlots`): the per-group twin
  of `composite_slots`, unique on (assignment, student) and on (assignment,
  group, round, slot). `CompositePool` names the pool a slot is dealt from:
  the assignment's, or a lab group's. `CompositeSlots` deals in the pool of
  the session the student plays in (`CompositePool.forDeal`): on open, the
  session they play in now; at the grading backstop, the session they
  submitted in. Every pool deals in the assignment's one order, so each
  group's image fills the same way. A student holds one slot per
  assignment, in whichever pool dealt it.
- A student with no slot and no session is dealt nothing: opening the page
  deals nothing, and a grading run renders slot 0 and records no
  contribution. The run grades.
- `composite_contributions.group_id` (`AddCompositeContributionGroup`, since folded into
  `CreateCompositeContributions`): a
  contribution fills the image of the group whose pool dealt its slot,
  whenever it is graded, also after the session closed. A lab's passing tile
  covers its slot in that lab's coverage (see "Lab goals: the items").
- `CompositeSnapshot.Scope` takes a group. The JSON feed takes `?group=`
  for staff and reads a student's own slot's group. The staff board, the
  stage's poll URL and the present page pass the group they show. A
  per-group composite with no group chosen shows no image.
- The scope locks once a slot is dealt: `setActivity` refuses to turn
  `runsPerGroup` on or off for a composite that holds a dealt slot
  (`compositeScopeLockedMessage`), because each slot sits in one pool.
- Remove on "Who joined" deletes the student's slot and tile in that group,
  with their rankings, so they are dealt again in the lab they play in.
- Known limit, accepted: a student holds one slot per assignment, so one
  who moves labs after being dealt keeps their tile in the first lab's image
  until staff remove them there.

### Spares per group

- `group_composite_spares` (`CreateGroupCompositeSpares`): the per-group
  twin of `composite_spares`, unique on (assignment, group, slot). It is a
  twin table for the same reason as the slots: the unique key on
  (assignment, slot).
- `CompositePool` reads and makes a pool's spares (`spares`, `newSpare`,
  and `spare(submissionID:)` for a job). `CompositeSpares.holes`, `status`,
  `request`, the job's slot inputs and `record`, and the snapshot's spare
  fill, all read the pool of the student's own tile.
- A student fills holes in their lab's image only while they play in that
  lab's open session (`CompositeSpares.playsInSession`). After the close,
  the result page offers no button, and a request returns "The class
  session is closed."
- A lab's passing spare covers its slot in that lab's coverage.
- Remove on "Who joined" also deletes the student's finished spares in the
  group, with their jobs. A spare that is still grading stays, so the
  runner's report finds its job, and its tile shows if it passes.

### Every lab's image

- The staff leaderboard of a per-group composite ends with "Every lab's
  image" (`CompositeLabsPresentation`, `CompositeLabsSection`): one stage per
  lab whose session has ended, in the group set's order, each with the lab's
  name and its progress. A lab whose session is open, or never opened, is not
  in it. Each stage reads its lab's snapshot when the page opens and once
  more at the first poll, then stops, because the close is past. The board's
  5-second refresh does not build the section. The name is "labs", not
  "gallery", because the gallery is a compositor kind.
- Staff only, as the composite board is: a student sees only their own tile.
  The maintainer decided that this stays staff-only.
- `CompositeStage` takes the slider's id, so two animated stages on one page
  do not share one.

### Lab goals

- Each lab's goal is counted from that lab's own work, and each student earns
  their own lab's bonus (the maintainer's decision). One lab's result does
  not depend on another's.
- `group_achievement_results` (`CreateGroupAchievementResults`): the
  per-group twin of `achievement_results`, unique on (test setup, group,
  achievement). It is a twin table, because `achievement_results` is unique
  on (test setup, achievement) and SQLite, still supported then, could not
  drop that key.
- `LabGoalGroups`: a student's lab is the group of the session they joined
  last, else the group they are a member of. A removed join, a join after
  the deadline and a removed lab do not count, so a student's lab, and with
  it their bonus, cannot move after the goal freezes. The sweep and every
  grade path read this one rule. One student's lab reads only that student's
  rows (`lab(of:)`), so the LEARN push stays cheap.
- The sweep (`writeLabGoalSnapshots`) writes one snapshot set per lab of the
  course's first group set, over the enrolled students whose lab it is. A
  lab's snapshot locks at the deadline. Every goal shape is counted per lab:
  a grade goal, a goal with no condition, an `itemsCovered` goal and a
  `classCoverage` goal. So a per-group activity has no whole-class snapshot
  (`LabGoalGroups.classSnapshots` is empty for it).
- The bonus: `classGoalBonusPoints(…, userID:)` reads the student's lab's
  snapshots on the result page and the LEARN push, and the grades CSV reads
  them through `ClassGoalBonusTable`. A student in no lab earns no lab
  bonus. The result page's goals show the student's lab
  (`LabGoalGroups.snapshots(…, userID:)`, then `classGoalViews`).
- Course delete removes both snapshot tables and the lab coverage
  (`LabGoalGroups.deleteClassGoalData`).
- Known limits, accepted: turning `runsPerGroup` off resumes the whole-class
  snapshot, which the sweep did not update while the activity ran per
  group. A removed group's snapshot stays as it was, and its students count
  in no lab. A staff edit after the deadline (Remove on "Who joined", a
  removed lab) can change a student's lab, and nothing re-pushes the
  grade; "Push all" settles it.

### Lab goals: the items

- `group_class_item_coverage` (`CreateGroupClassItemCoverage`): the
  per-group twin of `class_item_coverage`, unique on (test setup, group,
  item). It is a twin table, because `class_item_coverage` is unique on (test
  setup, item) and every lab covers the same items. It has no foreign key to
  the user, as in the class's table: coverage never retreats when a student
  drops. `UserReferenceScanTests` lists its `user_id` as kept on purpose.
- Writers, each first finder in the lab wins (`recordLabItemCoverage`):
  - `recordClassItemCoverage` writes the items for the lab of the session
    the student submitted in, and for nobody without one;
  - a lab's passing composite tile covers its slot in its pool's lab, and
    the holder's own tile takes the slot back from a spare there too
    (`CompositeContributions.cover`);
  - a lab's passing spare covers its slot in its pool's lab.
- The sweep counts an `itemsCovered` goal per lab, over that lab's
  coverage, with breadth over the lab's students.
- Known limits, accepted:
  - The instructor's coverage section on the assignment page shows the
    whole class's coverage only, so it is empty on a per-group activity. A
    lab picker there is later work.
  - An item counts for the lab of the session it was submitted in, and a
    student's breadth counts in their lab (`LabGoalGroups`). A student who
    submits in one lab and then joins another covers items in the first and
    counts toward breadth in the second, as a composite tile does.
  - `class_item_coverage` rows written while an item goal on a per-group
    activity was counted for the whole class are not moved to a lab. The lab
    goals count from the first lab coverage on.
  - Turning `runsPerGroup` off counts the item goal for the whole class
    again, from `class_item_coverage` only, which no writer filled while the
    activity ran per lab. The lab coverage stays and is not read. This is the
    same as the grade goal's snapshot.

### Lab goals: the corpus

- `class_coverage_runs.group_id` (`AddClassCoverageRunGroup`, since folded into
  `CreateClassCoverageRuns`): nullable,
  because the table's only unique key is the submission. Nil is a run of
  the whole class, which is every run made before the column.
- A student's new result schedules the corpus run of the lab of the session
  they submitted in, and none without one
  (`scheduleClassCorpusRun(afterSubmission:…)`). A lab's corpus is
  assembled from the students whose lab it is (`LabGoalGroups`), so the
  corpus and the goal's breadth count the same people. Each lab is
  debounced on its own, so two labs grade at once.
- `latestClassCoverageRun(…, groupID:)` reads one lab's runs. With no group
  it reads the whole class's only, never a lab's.
- The sweep counts a `classCoverage` goal per lab, over the lab's latest
  completed run.
- Known limits, accepted:
  - A lab's corpus holds the latest submission of each of its students,
    wherever it was made. A student who moved labs brings their work to the
    new lab's corpus. The old lab's last run keeps their work until another
    submission in that lab starts its next run.
  - Remove on "Who joined" changes a lab's students, so the lab's next
    corpus run leaves out a removed student's work, and the coverage number
    can drop before the freeze. Item coverage keeps a removed student's
    items. The run already completed keeps their work until the next one.
  - A submission made after its session closed schedules no lab run, as it
    covers no lab item and does not rank (maintainer decision 1). A later
    run in the lab includes it, because the corpus reads each student's
    latest submission.

### The LEARN sync

- **The readers.** `BrightSpaceAPIClient.fetchSections` reads
  `GET /d2l/api/lp/(version)/(orgUnitId)/sections/`. The Valence reference
  (`res/groups.html`) gives its return as a JSON array of `SectionData` in
  the Fetch form: `SectionId`, `Name`, `Code`, `Description` and
  `Enrollments`, the D2L user IDs of the explicitly enrolled users. Only that
  form carries `Enrollments`. The paged section list (`sections/paged`) does
  not, so the reader does not use it. The group-category and group lists
  return a bare JSON array too, and the readers read the bare array
  (`fetchArray`). `BrightSpaceGroupReaderTests` stubs the documented shapes.
- **The sync.** `LearnGroupSyncService` runs every ten minutes. It reads each
  synced set of a course that is bound to a LEARN org unit and is not
  archived: a `learnSections` set reads the Sections, a `learnGroups` set
  reads the category that its external ID names. The classlist maps each
  member to a student of the course, as the grade push does
  (`BrightSpaceIdentityIndex`). `CourseGroupStore.applySync` writes the
  result in one transaction:
  - a group matches by external ID, so a renamed section keeps its group;
  - Quest's class-section names are shortened (`QuestGroupName`):
    `1271-HLTH.230.101.1.LAB` becomes "Lab 101", by the section number and a
    word for the component (LAB, TUT, SEM and a few more). Each name is
    decided on its own: it keeps LEARN's name when its short name would
    clash with another listed group (a cross-listed pair, HLTH 230 101 and
    HLTH 630 101) or with a lab the set kept after LEARN dropped it, so no
    two labs share a name and one odd group changes no other. A group made
    in Chickadee under either name matches, and a group synced under the
    long name is renamed in place (same row, so sessions and boards keep
    it); readers that print the name, such as the data export and the
    attendance title, show the new one;
  - a new group goes at the end, in natural name order;
  - a group that LEARN no longer lists loses its members. It is removed as
    `removeGroup` removes it only when it never held a session. A lab that
    held one stays active, because `LabGoalGroups` and the boards read active
    groups only: removing it would take its joins, its board and its
    students' class-goal bonus with it, and a sync must not do that;
  - a removed group that LEARN lists again comes back as the same row;
  - an empty group list or an empty classlist changes nothing. A course
    whose labs or students all vanish at once is far more likely a LEARN
    fault than a real change;
  - every membership of the set is replaced, so a student who moved changes
    group, and a student whom the classlist cannot match is in no group;
  - a student in two groups of the set is placed in the first that LEARN
    lists.
- **A new student is placed at first sign-in.** When a pending pre-enrolment
  becomes an enrolment at sign-in (`resolvePendingPreEnrollments`, for
  example a student imported from the LEARN classlist), the sign-in starts
  one run of that course's sync in the background
  (`startLearnGroupSyncAfterClaim`, `LearnGroupClaimSync.swift`). It is the
  same `syncLearnGroupSet` and `applySync`, for a course with a synced set,
  an org unit, a resolvable client and no archive. It runs after the sign-in
  has answered; a LEARN failure is logged, and the student waits for the
  ten-minute sweep. A gate allows one run per course every 45 seconds: a
  claim while a run waits is covered by it, and a claim after a run started
  schedules one trailing run at the end of the window, so a class signing in
  together reads LEARN a few times, not once per student. The gate is per
  process. A student enrolled any other way (the CSV or username form with an
  existing account, the staff form, LTI) waits for the sweep or "Sync now".
- Only a synced set is written by the sync (`CourseGroupError.setNotSynced`),
  and only a manual set is written by hand.
- **One set per course.** A unique index on `course_group_sets.course_id`
  (`idx_course_group_sets_course`, `CreateUniquenessIndexes`) holds it. "Create
  set" and the source switch (`CourseGroupStore.setSource`) treat a lost race
  as the set that won. More than one set per course would need that index
  dropped and every reader of "the course's first set" changed.
- **The migration.** `MoveLearnSectionCategoryToGroupSet` (since deleted,
  after production ran it) made one `learnGroups` set from a course's
  `brightspaceSectionCategoryID`, when the course had no set yet. The lab features read the course's first set, so a
  course that has a set keeps it. The sync does not write
  `APICourseEnrollment.brightspaceSection`, and the migration cleared the old
  names. Both fields stay in the schema, and nothing reads them. The data
  export has no `learnSection` field: the student's groups carry the lab.
- Known limits:
  - The sync places students only. An enrolled TA is in no group of a synced
    set.
  - A lab that LEARN dropped after it held a session stays on the pickers
    with no members, and its open session stays open. Nothing removes it: the
    Groups tab does not edit a synced set.
  - A student placed only by membership, with no join, follows LEARN: a sync
    after the deadline can move their lab. A graded student joined a session,
    and a join up to the deadline decides their lab, so only a student who
    submitted through `POST /api/v1/submissions`, which skips the session
    gate, is exposed.
  - The migration makes a set with no groups until the first sync, and a
    course that has a set already gets no synced set. Both need a course that
    had the old category field set, which no form set.

### Pending students

A student imported from the LEARN classlist ("Import students from LEARN")
or a CSV is a pre-enrolment (`APIPreEnrollment`) until their first sign-in.
They have no account, so they cannot be a member, and before term the Groups
tab showed labs that were almost empty.

- **The table.** `pending_group_placements` (`APIPendingGroupPlacement`,
  `CreatePendingGroupPlacements`): pre-enrolment, set, group. Unique on (set,
  pre-enrolment), so one lab per pending student per set. Every key cascades:
  a sign-in or a removed pre-enrolment, a deleted set and a deleted group
  leave no row. A group that the sync removes (`markRemoved`) drops its rows
  too, and a change of source (`setSource`) drops the set's rows; the next
  sync writes them again.
- **The sync writes them.** `syncLearnGroupSet` matches each pre-enrolment of
  the course to the classlist by username, read as a LEARN cell is
  (`learnUsername(fromCell:)`) and normalised as every classlist match is
  (`BrightSpaceIdentityIndex`). A pre-enrolment holds no student number, so
  the username is the only key. `applySync` replaces the set's placements in
  the same transaction as the memberships (`replacePendingPlacements`),
  leaving out a pre-enrolment that a sign-in deleted while LEARN was read
  and locking the rest (`FOR KEY SHARE`) until it commits.
  Nothing writes a pending student into `course_group_memberships`.
- **The first sign-in places them.** `resolvePendingPreEnrollments`, and the
  Students tab's Register button, call `CourseGroupStore.placeClaimedStudent`
  after the enrolment and before the pre-enrolment is deleted: the student
  joins the stored lab, in a set that LEARN still syncs and a group that is
  not removed, unless they are already in a group of that set. The claim-time
  sync (`startLearnGroupSyncAfterClaim`) and the sweep then correct any drift
  from LEARN.
- **The tabs show them.** The Groups tab counts each lab as "12 students · 30
  pending" and its roster lists pending students after members, marked
  Pending. The Students tab's Group column shows a pending row's lab muted,
  beside the row's Pending badge, with no select.

### The source picker

The source control is on the Groups tab, not the BrightSpace tab. The Groups
tab shows the groups that a source fills and already has the instructor gate
that a group change needs; the BrightSpace tab is open to TAs. It offers the
course's Sections and each of its LEARN group categories. The 2026-10-19
choice offered the Sections only; UW's labs turned out to be a group category
(maintainer decision 2), so the picker lists both.

- **The controls.** When the course is linked to a LEARN org unit and the
  deployment has BrightSpace credentials, an instructor sees "Read from
  LEARN" (beside "+ Add" on a manual set, below "Create groups" when the
  course has no set) and, on a synced set, "Change source". Each is a link to
  `GET /instructor/groups/learn-source`.
- **The picker.** That route reads the course's group categories from LEARN
  (`fetchGroupCategories`) and renders the tab with a radio group: "LEARN
  Sections" and one "Group category: <name>" per category, the current source
  checked. Only following the link calls LEARN; the tab itself never does.
  Opening it changes nothing. "Use these groups" confirms when it replaces
  groups that exist.
- A synced set says where its groups come from and when Chickadee last read
  them (relative time). It has "Stop syncing", which keeps the groups and
  makes the set manual again, "Change source" and "Sync now" while the course
  is linked.
- **The routes.** `GET /instructor/groups/learn-source`, `POST
  /instructor/groups/source` (`source` is `learnSections`,
  `learnGroups:<categoryID>` or `manual`) and `POST /instructor/groups/sync`,
  in `InstructorDashboardRoutes+GroupSource.swift`. Each writes or reads the
  active course, at the instructor floor, in a course that is not archived,
  as the other Groups writes do. `CourseGroupStore.setSource` makes the
  course's set when it has none, and sets the source and its external ID
  (the category). A category is checked against LEARN's list first. The set
  keeps its name; "Change source" shows which category is checked. Choosing a
  LEARN source syncs at once. When that first read fails, the route puts the
  set back as it was (source and external ID), or deletes the set it made, so
  the groups stay editable and the error is true.
- **A switch keeps the labs.** `applySync` matches an active group made in
  Chickadee (no external ID) to the LEARN group of the same name, in any
  letter case, and gives it that external ID. A removed one stays removed,
  because a removed group counts for nobody, and LEARN gets a new group. A lab
  keeps its row, its sessions, its joins and its board when the set switches
  to LEARN, and no second lab of the same name appears.
- **A switch ends the join placements.** After a change of source or of
  category succeeds, `CourseGroupStore.endJoinPlacements` clears
  `placed_in_group` on every attendance row of the set's groups. A failed
  first read keeps them. A placement from before the change is no longer the
  join's to undo, so Remove keeps a membership that LEARN or the old source
  gave.
- Known limits:
  - Switching from one LEARN source to another (Sections to a category, or
    one category to another) leaves the old source's labs that held a
    session as active groups with no members, by the sync's rule for a group
    that LEARN no longer lists. Students who joined one keep it for the lab
    goal (`LabGoalGroups`), so no grade changes, but the boards list the old
    labs beside the new ones. Choose the source before the first lab.
  - When a manual set becomes a LEARN set, a manual group whose name no LEARN
    group has, and that held a session, stays with no members.

### Lab times

Each lab shows when it meets, read from UW's public Schedule of Classes. It
never shows where. UW removed rooms from public data on purpose, for campus
safety, so Chickadee reads no room, stores no room and has no field for one,
not even a manual one. The UW Open Data API was not used: its key
registration failed (HTTP 500), and it drops rooms too.

- **The page.** `GET https://classes.uwaterloo.ca/cgi-bin/cgiwrap/infocour/salook.pl?level=under&sess=1271&subject=HLTH&cournum=230`
  needs no key and returns an HTML table (`UWScheduleQuery`). The subject
  and catalog number come from the course code (HLTH230 is HLTH and 230). The
  term code is Quest's: 1, the year counted from 1900, and the start month,
  from the course's term (Winter 2027 is 1271). A course with no term, or a
  code that is not a subject and a number, gets a clear error and no fetch.
  The undergraduate listing is read first and the graduate one when the first
  lists no such course.
- **The parser.** `UWScheduleParser` reads the section table under the course
  whose subject and catalog match exactly (a query for 221 also lists 221L).
  It finds the Class, Comp Sec and Time Days/Date columns by their headings
  and counts each cell's COLSPAN, so a continuation row (an extra meeting or
  date) and a "Reserve:" row that carries a meeting line up with their
  section. A blank cell, TBA, "Closed Section" or "Cancelled Section" is no
  meeting. Times carry no AM or PM: an hour before 8 is afternoon, and an end
  before its start is twelve hours later (UW classes run from about 08:30 to
  22:00). An evening class that starts at 8 or later would read as morning;
  none was seen. The day letters are M, T, W, Th, F, S and U.
  `UWScheduleParserTests` runs it against saved real pages in
  `Tests/Fixtures/uw-schedule/`.
- **A changed page fails loudly.** No heading, no course table, a missing
  column or a time cell in an unknown form is an error
  (`UWScheduleError.isPageChange`), logged as an error. It never reads as
  "no labs".
- **The match.** A group named as its section ("Lab 103", or Quest's full
  `1271-HLTH.230.103.1.LAB`) is that section (`UWSectionKey`); a full name of
  another course (a cross-listed HLTH 630) is not. The group stores the class
  number (`course_groups.class_number`) and one `course_group_meetings` row
  per meeting: day letters, start and end in minutes after midnight, and the
  first and last date of a meeting listed by date, as ISO text so no time
  zone moves it. A group that matches no section stores no time and shows
  none.
- **One transaction.** `LabScheduleService.store` holds the set's row (`FOR
  UPDATE`), replaces the meetings of every active group of the set, and sets
  `schedule_fetched_at`, `schedule_checked_at` and clears `schedule_error`. A
  fetch or parse that fails writes only `schedule_checked_at` and
  `schedule_error`, so the stored times stay and the tab shows why.
- **The triggers.** "Fetch lab times" on the Groups tab (`POST
  /instructor/groups/lab-times`, course staff from TA up, a course that is not
  archived) reads at once. `labScheduleRefreshMonitor` ticks every hour and
  reads each LEARN-synced set again when its last try is a day old, in a
  course that is not archived and records a term. A manual set is read only
  by the button. A LEARN sync that adds or renames a group clears
  `schedule_checked_at`, so the next hourly tick reads the times for it.
- **Where it shows.** Each lab row on the Groups tab, under its name ("Fri
  2:30–4:20 PM", or "Mon 2:30–5:20 PM, 6 dates"); the lab roster lists the
  dates of a lab that meets on some weeks only; and the student's lab chip on
  a per-group board. The tab says when the times were last read, or, in one
  sentence (`UWScheduleError.summary`), why the last read failed; the log
  carries the detail. Staff and the board's poll fragment skip the read.
- **TLS.** The host sends an incomplete chain: its leaf is issued by
  "GlobalSign GCC R46 OV TLS CA 2025", but it sends another intermediate, so
  curl and NIOSSL fail with "unable to get local issuer certificate" (Safari
  fetches the missing one from the leaf's AIA address). Verification stays
  on. `UWScheduleFetcher` adds the one bundled intermediate
  (`UWScheduleTrustAnchor`) to the system trust roots for its own client,
  which reaches only this host and follows no redirect. It goes through the
  deployment's outbound proxy when one is set, and sets its own timeouts
  (`OutboundHTTPClientSetupTests` names it). It runs on NIOPosix,
  so NIOSSL verifies on macOS and Linux alike; the chain must still end in
  GlobalSign Root R46 from the system store.
- **Refreshing the intermediate.** When fetches fail with a certificate error,
  or before 2029-06-23 when the bundled one expires, read the leaf's issuer
  address, download it and convert it to PEM. Run these one at a time. The
  first prints the "CA Issuers" address; use it in the second if it is not
  the one shown. The third prints the details for the header, and the fourth
  writes the PEM:

  ```bash
  openssl s_client -connect classes.uwaterloo.ca:443 -servername classes.uwaterloo.ca < /dev/null 2>/dev/null | openssl x509 -noout -ext authorityInfoAccess
  ```

  ```bash
  curl -sS -o issuer.crt http://secure.globalsign.com/cacert/gsgccr46ovtlsca2025.crt
  ```

  ```bash
  openssl x509 -inform DER -in issuer.crt -noout -subject -issuer -enddate -fingerprint -sha256
  ```

  ```bash
  openssl x509 -inform DER -in issuer.crt -out issuer.pem
  ```

  Paste `issuer.pem` into `UWScheduleTrustAnchor.pem` and update the subject,
  issuer, expiry and fingerprint in its header. `UWScheduleParserTests`
  checks that it loads. Then check a fetch with the system roots plus the new
  certificate:

  ```bash
  cat /etc/ssl/cert.pem issuer.pem > bundle.pem
  ```

  ```bash
  curl -sS -o /dev/null -w "%{http_code}\n" --cacert bundle.pem https://classes.uwaterloo.ca/
  ```

## Deferred: what the same model can carry later

These are not needed for a session in a room. They are listed so the model is
not redesigned when one of them is wanted.

- **Per-group deadlines.** A table of (assignment, group, opens_at, due_at)
  folded into `effectiveDueAt`. The blast radius is every student-facing read
  of `assignment.dueAt` (29 files when this was counted), and the
  post-deadline reveal would need a rule for which group's deadline it waits
  for.
- **A TA's roster filtered to their groups.** Soft: a default filter on the
  Students tab and the submissions list. The per-course gates do not change.
- **A `team` kind with a shared submission.** A set of kind `team` and a
  submission that belongs to a group. The hook is `APISubmission` ownership.
  The in-lab version is pairs formed in the room by a second join code, and
  it is a separate design.

## Sources

- 1EdTech, Course Groups Service glossary entry:
  <https://learn.1edtech.org/mod/glossary/showentry.php?eid=154>
- D2L, LTI Advantage v1.3 knowledge-base article (the services D2L lists):
  <https://community.d2l.com/brightspace/kb/articles/23660-lti-advantage-v1-3>
- D2L, creating and updating sections through the API:
  <https://community.d2l.com/brightspace/kb/articles/1171-creating-updating-sections>
- University of Waterloo, Schedule of Classes (the page "Lab times" reads):
  <https://classes.uwaterloo.ca/under.html>
- D2L Valence, groups reference:
  <https://docs.valence.desire2learn.com/res/groups.html>
- Minnesota State, what the Groups tool export contains:
  <https://servicedesk.minnstate.edu/TDClient/30/Portal/KB/PrintArticle?ID=411>
