### Fixed

- **The mutation report reads extension files.** `Tools/mutation/report.py` did not accept a `+` in a file name, so for a file such as `WebRoutes+IndexLoading.swift` no guard matched, and every real survivor was listed as a phantom with a score of 100%. The pattern now accepts `+` and `-`, and a self-test pins it.
