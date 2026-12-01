### Changed

- **Tests: the suite editor refuses a malformed item.** `SuiteRouteTests` now sends `PUT /suite` with a `family` row that has no family, a `check` row that has no check, and a row of an unknown kind. Each save is refused with 400 and its reason, and the suite stays as it was.
