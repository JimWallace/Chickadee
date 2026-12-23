### Changed

- **Tests for APIServer mutation survivors (batch 41).** New tests check the walk that counts a student's files for the editor storage quota. It leaves out a protected file in a folder of the setup by its whole path, it counts files at every depth that are not protected, and it counts a user folder reached through a linked parent folder as it counts the real folder. No behaviour changes.
