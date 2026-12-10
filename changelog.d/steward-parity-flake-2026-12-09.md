### Changed

- **CI flakiness: Family 12.** `docs/ci-flakiness.md` records a flake of `PersonalizationGradingParityTests`. A process stall made the evaluation subprocess of the worker claim time out, and the claim then sent the job with no personalized inputs and no log line. The entry gives the evidence and the product decision that is open.
