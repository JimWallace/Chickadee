### Changed

- **Tests for APIServer mutation survivors (batch 80).** New tests check the GitHub App secrets file and the visibility audit row. An empty secrets file loads as nil, a file that does not decode throws, and a write that the file system refuses throws `secretsNotWritten` and leaves no file. A visibility change that is not a side effect of another action records no `reason` key. No behaviour changes.
