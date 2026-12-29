### Changed

- **Tests for APIServer mutation survivors (batch 92).** A new test pins the default limits on the editor's contents write routes: an app that sets no limits allows 25 MiB of files per student and 240 writes a minute per user. The existing tests already killed every hand mutant of `MultipartFileList`. No behaviour changes.
