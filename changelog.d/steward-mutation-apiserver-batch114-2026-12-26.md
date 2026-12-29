### Changed

- **Tests for APIServer mutation survivors (batch 114).** New tests check the cross-origin isolation helpers on a response. The helper replaces an earlier value of each of the three isolation headers, so a response never carries two conflicting policies, and it adds `Vary: User-Agent` to a `Vary` the response already has, for every browser engine. No behaviour changes.
