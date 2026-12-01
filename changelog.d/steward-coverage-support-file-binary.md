### Changed

- **Tests: `get_support_files` refuses to read a binary support file.** `GetSupportFilesToolTests` now puts a binary `logo.png` in the setup zip. The tool lists the file, and refuses to read it as not UTF-8 text instead of returning garbled content.
