### Fixed

- **The `contract-change` check no longer shows a cancelled run.** A pull request that was opened with labels ran the check once for each event, and all runs but one were cancelled. Now a label event runs the check only for the `minor-release` label.
