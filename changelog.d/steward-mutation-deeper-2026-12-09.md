### Changed

- **Tests for the first mutation run on the manifest and setup-zip helpers.** A mutation run over `ManifestJSON.swift` and `TestSetupZipHelpers.swift`, which no earlier run had mutated, found places that no test read: the family id of the entry with a given name, the families and checks that no generated entry names, the Makefile check of a new runner setup, and each reason to fill a setup's shared directory alone. New tests in the existing suites now pin each one.
