### Changed

- **Tests: `delete_support_file` refuses a file that a pattern family generates.** `DeleteSupportFileToolTests` now asks the tool to delete a generated test. The tool refuses with a pointer to `delete_suite_item(familyID:)`, and the file stays in the setup zip.
