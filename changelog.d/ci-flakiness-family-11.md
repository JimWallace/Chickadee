### Changed

- **CI flakiness: Family 11.** `docs/ci-flakiness.md` now describes a chromium editor smoke failure: the xeus-python kernel fetches all of its packages and never reports idle. It occurred on the scheduled `browser-probes` runs of 2026-12-04 and 2026-12-08, and a re-run passed. The cause is not known yet; the entry names the diagnostics to capture next.
