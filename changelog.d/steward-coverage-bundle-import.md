### Changed

- **Tests: a course bundle import refuses more malformed bundles, and takes an older bundle's starter notebook from its zip.** The import suites now prove that an unknown dataset format, a non-CSV dataset in a version 2 bundle, a missing submission file and a bad content attachment name each stop the import before it creates the course.
