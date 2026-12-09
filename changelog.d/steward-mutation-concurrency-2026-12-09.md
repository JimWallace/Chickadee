### Fixed

- **Single-shard mutation runs no longer cancel each other.** `mutation-weekly.yml` now keys its concurrency group on `only_shard`, so a dispatch for each lost shard runs on its own. Before, all runs shared one group, and GitHub cancelled the older of two pending runs. A full sweep still never runs twice at once.
