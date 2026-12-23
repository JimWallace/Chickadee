### Fixed

- **Exact coverage counts in the nightly report.** The nightly coverage run now builds with atomic coverage counters. Parallel tests lost counter increments, so the lcov report showed negative counts (2^64-1) and a 0 count on a line that a test reaches, which hid or invented coverage gaps.
