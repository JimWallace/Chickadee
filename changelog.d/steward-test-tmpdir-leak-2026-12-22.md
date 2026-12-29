### Changed

- **A quota test no longer leaves files in the temporary folder.** The test that checks that the server's own files do not count toward the editor storage quota wrote its setup archive and its shared dataset next to its temporary folder, not in it, so each run left two files behind. They now go in the temporary folder and are removed with it. The test checks the same things. No behaviour changes.
