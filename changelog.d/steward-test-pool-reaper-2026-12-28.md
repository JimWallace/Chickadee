### Fixed

- **Test schemas that a killed test process left are reclaimed.** The pooled Postgres test schemas now carry their pool's creation time in their name, and each new pool drops the pool schemas that are more than 24 hours old. Before, a test process that was killed (as Muter does often) left about 100 tables per schema in a developer's long-lived test database. Schemas with the old name format are not dropped by code.
