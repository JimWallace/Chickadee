### Changed

- **The nightly steward keeps parallel work items from colliding and from filling the disk.** Each work item uses its own scratch folder and deletes its `.build` when its pull request is open. Step 1 deletes old `.build` caches when the disk is low.
