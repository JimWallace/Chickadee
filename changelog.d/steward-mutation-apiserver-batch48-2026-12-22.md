### Changed

- **Tests for APIServer mutation survivors (batch 48).** New tests pin the `validation.variantFailed` authoring finding: a pending variant is not reported, and an outcome that errors or times out is listed as failing. A test also pins the `starter.errorsInsteadOfFails` finding: several erroring tests share one finding, and a test with no name is named by its script. No behaviour changes.
