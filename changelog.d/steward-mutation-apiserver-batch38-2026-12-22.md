### Changed

- **Tests for APIServer mutation survivors (batch 38).** New tests check the gate in front of result ingest and the search for an assignment's reference solution. Each runner report gets the stale-claim reason that its row and its report give: a row with no claim time or no runner is not claimed, an empty runner id counts as no runner id, and a wrong claim token is an earlier claim. The solution search uses the newest validation run of the setup, skips an empty file in every source, and keeps its fixed order whatever order a caller gives. No behaviour changes.
