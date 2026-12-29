### Changed

- **Tests for APIServer mutation survivors (batch 32).** New tests check the secret-reveal token store. A classmate's spend does not reveal secret results for a student. A spend on one assignment is not a spend on another. A staff re-grant for another student or another assignment does not give a token back. A spend that the database refuses throws an error. No behaviour changes.
