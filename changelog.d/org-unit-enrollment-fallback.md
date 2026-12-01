### Fixed

- **Linking a course works with UW's LEARN API role.** The `sphs-dev` role may read classlists but not the org structure, so confirming an org unit answered 403 in every course, enrolled or not. On that 403 Chickadee now confirms the course through the service account's own enrollment in it, which also gives the course name.
