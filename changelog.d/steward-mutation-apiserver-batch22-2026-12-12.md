### Changed

- **Tests for APIServer mutation survivors (batch 22).** New tests pin that the result page's reveal gates (`studentRevealGates`) give the same release deadline and solution answer as their database forms, for each solution policy and each release-hold choice. They also pin that the deadline sweep closes a row whose override is NULL, and that a scheduled open that validation blocks logs one warning. No behaviour changes.
