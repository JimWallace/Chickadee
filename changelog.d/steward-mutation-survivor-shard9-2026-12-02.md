### Changed

- **A test for the end of script output capture, from the shard 9 re-run of the 2026-12-01 mutation sweep.** The sweep found that `ScriptCapture` could signal completion at the first stream's EOF in place of the last, and no test failed; the later stream's output would then be cut short. `ScriptCaptureStreamTests` now runs a script whose background child writes to stderr two seconds after stdout closes and the main process exits, and checks that the line arrives. No product code changes.
