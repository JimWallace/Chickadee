### Changed

- **New tests for two error paths of the lab-times read.** The coverage report showed two branches of `LabScheduleService.read` that no test reached. One test checks that a course code with no catalog number (for example "LEARN-SANDBOX") is refused before any page is fetched. The other checks that a fetch error of another type is reported as a failed fetch. No product code changed.
