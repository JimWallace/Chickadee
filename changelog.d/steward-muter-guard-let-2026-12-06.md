### Fixed

- **A mutation run no longer removes a `guard let`.** The patched Muter removed a whole `guard let` statement as a side effect. The next use of the bound name then did not compile, and the run could not mutate the file at all. `Tools/mutation/0003-keep-named-bindings.patch` now keeps a `guard` statement that has an optional binding or a pattern in its conditions, as it already kept a named `let`.
