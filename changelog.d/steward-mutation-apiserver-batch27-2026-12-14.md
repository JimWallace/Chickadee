### Changed

- **Tests for APIServer mutation survivors (batch 27).** New tests pin the grades export fold: the best grade per student and setup counts only student runs of the requested students and setups, takes the best row of each kind, keeps a legacy best of 0, and reads a full mark in the grade columns beside a legacy row. Two new fold cases pin the full-mark tolerance and the full-mark test when the total points are 0. No behaviour changes.
