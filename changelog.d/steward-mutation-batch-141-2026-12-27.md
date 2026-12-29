### Changed

- **Tests for APIServer mutation survivors (batch 141).** Two new tests check the zip phase of the pattern-family apply. A data-frame notebook check writes its script and its expected-CSV sidecar, a re-apply that keeps the check deletes neither file, and a re-apply that removes the check deletes both. A hand-written script in the authored items goes into the zip with the global inputs inlined. No behaviour changes.
