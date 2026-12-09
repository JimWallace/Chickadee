### Fixed

- **The slow mutation shards now finish.** The weekly mutation sweep lost three or four shards to the 180-minute job limit on 2026-12-02 and 2026-12-08. The mutate job now allows 300 minutes. The `--plan` estimate in `scripts/mutation-run.sh` now uses the costs measured on 2026-12-08 (run 48117989506): ~32 min fixed, ~65 s per mutant, one mutant per ~25 LOC.
