### Changed

- **Mutation triage: a check by hand uses the sweep's toolset.** `docs/mutation-triage.md` now tells you to build a hand mutant with `--toolset Tools/mutation/warnings-not-errors.json`. Without it, a mutant that only makes a warning does not compile, and the failed build looks like a kill. In the 2026-12-22 triage, 7 of 14 survivors gave this false kill.
