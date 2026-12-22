### Changed

- **Tests for APIServer mutation survivors (batch 36).** New tests check the claim walk and the stuck-job reaper. A walk loads the requirements of one setup once, and loads them again for another setup. A walk that claims nothing reports only the first blocked job, once. A targeted job that another runner claims after the wait is logged. The reaper puts back only assigned jobs, includes a job that is exactly at its limit, ignores finished matches when it extends the limit, and logs each job it puts back. No behaviour changes.
