### Changed

- **Mutation batch 133 (APIServer).** New tests pin `JupyterLiteConfigFlagMiddleware` (only a GET of a config under `/jupyterlite/` with no `..` in the path is rewritten; the rewritten config is JSON with `no-cache`; a public directory without a trailing slash resolves; each injected change alone makes a rewrite; WebKit removes only the service-worker manager) and `StaffProvisioning` (the placeholder rule for each sign-in mode, the `staffError` messages, and the audit entries of a placeholder and of an existing account). No product code changed.
