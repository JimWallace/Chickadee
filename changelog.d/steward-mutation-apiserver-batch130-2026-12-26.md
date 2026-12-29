### Changed

- **Mutation batch 130 (APIServer).** New tests in `DeleteSupportFileDependentsTests` call `deleteFileFromSetup` directly. They check each refusal (a file not in the setup, a generated file, a file attached from the course library), the removal of a suite entry, and the cleared-mark result. No product code changed.
