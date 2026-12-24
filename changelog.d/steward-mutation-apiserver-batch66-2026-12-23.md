### Changed

- **Tests for APIServer mutation survivors (batch 66).** New tests check the MCP principal on a request and the staged-upload row. Each surface's principal keeps its acting OAuth client, and setting a surface's principal to nil clears that slot only. A new upload row keeps every value it is made with. No behaviour changes.
