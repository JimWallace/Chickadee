### Changed

- **Tests: `create_pattern_family` refuses a parallel array of the wrong length.** `CreatePatternFamilyToolTests` now sends a case whose `argsProvided` or `argVarRefs` has a different length from its `args`. The tool refuses it with the field named, and saves nothing.
