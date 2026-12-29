### Changed

- **Chickadee's editor extension builds against JupyterLab 4.6.7 packages** (`@jupyterlab/apputils` 4.7.7, `cells`, `notebook` 4.6.7, `coreutils` 6.6.7, `services` 7.6.7, `@lumino/widgets` 2.11). These are build-time only: JupyterLite supplies them at run time, and the built extension bundle is unchanged. It replaces Dependabot #3468, which conflicted with #3591.
