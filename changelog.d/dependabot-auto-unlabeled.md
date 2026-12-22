### Fixed

- **A Dependabot update is judged again when its `minor-release` label is removed.** `dependabot-auto.yml` now also runs on `unlabeled` for that label, because before a removal started no run and a build-only update such as #3358 waited without auto-merge (#3456).
