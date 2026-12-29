### Fixed

- **A rare flake in the lab schedule refresh test.** The test read the schedule again at exactly 23 hours after the time it gave the sweep. The stored check time can decode up to about 100 ns later than that time, so the instant could read as "not yet". The test now adds the 23 hours to the stored check time, which is exact, so it still tells `<` from `<=`.
