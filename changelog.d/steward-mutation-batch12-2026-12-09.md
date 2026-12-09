### Changed

- **Tests for two APIServer mutation survivors (batch 12).** A mutation run over fourteen APIServer files found two places that no test read: the parameter list of the reference function in the differential test template, and the options of the failure-detail select in the notebook-check form. New tests in the existing suites now pin both.
