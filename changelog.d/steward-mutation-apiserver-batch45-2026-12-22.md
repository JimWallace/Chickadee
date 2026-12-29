### Changed

- **Tests for APIServer mutation survivors (batch 45).** New tests check the MCP list cursor and the `timing.margin` authoring check. A cursor with a negative offset or a prefix other than `offset:` is refused. The timing check reads a test's own time limit before the assignment's, reports only a solution that uses more than half of the limit, rounds the time it reports to one decimal and the limit it suggests up to a whole second, and names a test that has no name by its script. No behaviour changes.
