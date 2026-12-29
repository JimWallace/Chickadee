### Changed

- **The revendor check prints the files that differ to its log.** Before, only the job summary had the list, and the CLI and an agent cannot read a summary. A failure such as the one in #3594 can now be diagnosed from the log.
