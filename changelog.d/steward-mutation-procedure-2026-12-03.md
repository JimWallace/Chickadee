### Changed

- **The mutation triage procedure reads single-shard re-runs.** A `mutation-weekly.yml` run dispatched with `only_shard` files no issue, so its survivors had no reader. Step 1 of `Tools/maintenance/mutation-survivors.md` now tells the steward to download the report of each such run after the sweep and triage its survivors.
