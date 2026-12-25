### Changed

- **Tests for APIServer mutation survivors (batch 95).** New tests check the LEARN org-unit binding and the registered GitHub App. A rebind clears the old org-unit name, a failed lookup keeps the transport's description, and auto-map stays in its course and fills an empty mapping. A registered App state carries its App, an unreadable secrets file is not reported as missing, the admin page names it, and `resolve` logs an unusable file at error level with its path and problem. No behaviour changes.
