### Changed

- **The dead-code scan skips accepted results.** `.periphery.yml` reads a checked-in baseline of the results that the weekly review keeps on purpose (Fluent properties, `CodingKeys`, required parameters). The weekly report now shows only new results. Each scan also writes a fresh `baseline.json` in its artifact.
