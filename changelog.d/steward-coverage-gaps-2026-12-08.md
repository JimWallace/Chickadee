### Fixed

- **Stratified apportionment no longer gives a stratum more rows than it has.** `DatasetMaterializer.apportion` scaled each stratum past its size when the budget was larger than the file (a budget of 10 over strata of 2 and 2 gave 5 and 5). The callers already refused such a budget, so no student received the wrong rows. The budget is now capped at the file's row count.

### Changed

- **Tests for seven pure-logic gaps from the coverage report.** New tests pin the GitHub submit and course-bind failure sentences, kernel inventory loading, the lecture load-test report, the class-goal rows on the submission page, the apportionment cap, and the script-text cache for a zip whose central directory is larger than the end-record window.
