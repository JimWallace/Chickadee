### Changed

- **Tests: the runner claim route handles a failed read while it builds the job.** `WorkerRoutesTests` now proves that a failed assignment seed read still hands out the job, and that a failed course seed read, a failed deal number read, or a forwarded host that is no URL authority fails the payload with 500 and leaves the claim for the stale-claim sweep.
