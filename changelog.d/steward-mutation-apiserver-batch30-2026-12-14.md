### Changed

- **Tests for APIServer mutation survivors (batch 30).** New tests pin the bulk enrollment by username and the pre-enrollment claim at sign-in. An enrollment or a pending row in a different course does not count as "already enrolled". The refused names come back sorted. The claim at sign-in names only the courses that it newly enrolled the user in. A username is at most 64 characters, and the allowed characters include `@` and `+`. No behaviour changes.
