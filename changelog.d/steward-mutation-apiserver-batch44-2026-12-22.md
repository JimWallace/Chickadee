### Changed

- **Tests for APIServer mutation survivors (batch 44).** New tests pin the capped UTF-8 reader of the MCP file-read tools: content of exactly the cap is not truncated, a cut inside a 4-byte character backs off 3 bytes, and a fault 4 bytes before the cut gives no text. A test also pins the `maxBytes` schema text. No behaviour changes.
