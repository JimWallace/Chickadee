### Changed

- **Tests for APIServer mutation survivors (batch 77).** New tests check the BrightSpace credential store and the background work owner. A save or clear of the global identity leaves the instructor identities. A saved row keeps who captured it. Saves of one scope that run at the same time all succeed and leave one row. The shutdown drain cancels the work it waits for, and it refuses new work from its start. The application keeps the owner that boot sets. No behaviour changes.
