### Changed

- **A build-only Dependabot bump no longer waits for a minor.** `dependabot-auto.yml` now treats an update as a contract change only when its files include a contract path, or when it already carries `minor-release`. Before, any bump to the extension or vendor lockfile was labelled, even when its rebuild left every shipped byte unchanged.
