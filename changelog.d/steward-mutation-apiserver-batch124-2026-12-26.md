### Changed

- **Tests for APIServer mutation survivors (batch 124).** New tests check the course sections and the web capture of assignment versions. The first section of a course is number 1, and the sections of another course do not change this. A section delete counts only the assignments of that section. A move reports the section it moved the assignment into. The capture middleware records a version for each 2xx response, records nothing for a response outside 2xx, and clears its list in both cases. A web version is labelled with the route pattern. No behaviour changes.
