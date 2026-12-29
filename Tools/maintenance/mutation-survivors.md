# Triage mutation survivors (weekly)

Goal: every new survivor of the week's mutation sweep has an answer. The
sweep runs on Tuesdays at 06:00 UTC and files an issue titled
"Mutation sweep: logic tier (<date>)". Read `docs/mutation-triage.md`,
`docs/mutation-trend.md` and `Tools/mutation/equivalent-mutants.json` first.
Follow the rules in `Tools/maintenance/README.md`.

1. Find this week's sweep issue. If there is none, report that and stop. If
   it says a shard produced no report, read that shard's job log, find why
   the mutated copy did not build, and fix that too.
   1. For a shard with no report, also find each run of `mutation-weekly.yml`
      that was dispatched with `only_shard` after the sweep. Get the list
      with this command:
      `gh run list --workflow mutation-weekly.yml --event workflow_dispatch`.
      Download the report of each run with this command:
      `gh run download RUN_ID -n mutation-report-N -D SCRATCHPAD/shard-N`.
      Treat the survivors in its `report.md` like the survivors of the
      sweep. The workflow files no issue for such a run on purpose, so the
      steward is the only reader of its report. If no such run exists,
      dispatch one per lost shard with this command:
      `gh workflow run mutation-weekly.yml --ref main -f only_shard=N`.
      Each shard has its own concurrency group, so the runs do not cancel
      each other. Before 2026-12-09 they shared one group, and GitHub
      cancelled the older of two pending runs.
2. Ignore the "Phantom mutants" sections. For each real survivor:
   1. Confirm it by hand: make the mutation and run the suite.
   2. Answer it one of three ways:
      - kill it with a test in the suite that already tests the type
        (Swift Testing). Add a new file only for a type that has no suite
        (`Tools/maintenance/README.md`);
      - record it in `equivalent-mutants.json` with an argument for why no
        reachable input tells the two versions apart (a label is not an
        argument);
      - if it shows a real bug, fix the bug minimally and add a test.
3. Branch `steward/mutation-survivors-<sweep date>` from `origin/main`. Add a
   changelog fragment, run `scripts/format.sh` and
   `scripts/format-lint.sh`, and run the new suites.
4. Open a pull request with a table: survivor, then "killed by <test>",
   "equivalent (reason)", "bug fixed" or "not done (why)". Reference the
   sweep issue and enable auto-merge.
5. Comment the table and the pull request on the sweep issue.

Do not chase the score. An equivalent entry is an argument, not a
suppression.
