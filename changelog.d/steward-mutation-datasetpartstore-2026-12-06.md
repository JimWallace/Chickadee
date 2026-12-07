### Fixed

- **A test now pins the retention period of a superseded dataset part.** A mutation run found that no test failed when the dataset part sweep removed a superseded fingerprint directory before its 24-hour retention ended. `DatasetPartStoreTests` now sweeps one minute before retention ends and checks that the directory and its mark are still there.
