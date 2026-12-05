### Changed

- **New tests for three identifier and file rules.** A mutation run on more APIServer helpers found six survivors, and new tests now kill all six. The tests check that a C++ name starts with a letter or an underscore, that Racket refuses `+inf.0`, `-inf.0`, `+nan.0` and `-nan.0` as names, and that a dataset write to an empty path makes a real file. No product code changed.
