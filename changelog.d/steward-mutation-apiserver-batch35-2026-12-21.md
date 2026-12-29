### Changed

- **Tests for APIServer mutation survivors (batch 35).** New tests check the runner claim path. A claim skips a row that another claim holds and does not wait for it. The held-poll count sees only pending rows and stops at its limit. The retest group fills only the part of the scan limit that both fresh pages left. Each candidate group reads only its own pending rows, in priority order. A starter run with a missing setup fails like a solution run. A walk that claims nothing reports a blocked job only when the caller asks. No behaviour changes.
