### Changed

- **Tests for nine APIServer mutation survivors (batch 13).** A mutation run over six APIServer files found places that no test read: the underscore in a module name of the AST-structure notebook check, the `language_info` name that notebook normalization fills, the absent and unavailable results of `resolveNotebook`, the entry that `extractNotebookFromZip` picks, and the size half of the freshness checks in the notebook bytes cache. New tests in the existing suites now pin each one.
