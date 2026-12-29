### Changed

- **Tests for APIServer mutation survivors (batch 67).** New tests check the GitHub submit failures and the LTI launch claims. Each GitHub submit failure shows its own sentence and keeps the query value that the submit page reads back. A launch token decodes its `nbf`, `azp`, deep-linking, AGS and NRPS claims, the time limits are the documented 60 seconds of clock skew and five minutes of age, and signature-time verification refuses an expired token but allows the skew. No behaviour changes.
