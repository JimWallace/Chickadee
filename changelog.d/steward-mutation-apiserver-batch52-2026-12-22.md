### Changed

- **Tests for APIServer mutation survivors (batch 52).** New tests check the `manifest.incoherent` authoring check and the join that the starter checks share. The coherence check reports every rule that the manifest breaks, in order, including the rules of the declared assignment type. A graded test that the solution did not pass, or did not run, is not reported as a starter error. No behaviour changes.
