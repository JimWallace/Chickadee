### Changed

- **Tests for APIServer mutation survivors (batch 75).** New tests check the vanity URL routes and the course loaders. The `/notebook` and `/leaderboard` suffixes redirect to their own pages. An admin with no enrollment resolves a vanity URL. A slug of another course, and a closed assignment for a student, give 404. `vanityPath` encodes each segment. The course and section loaders admit a role at the given floor. No behaviour changes.
