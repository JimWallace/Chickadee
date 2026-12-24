### Changed

- **Tests for APIServer mutation survivors (batch 71).** New tests check two content MCP tools. `set_grading_mode` trims whitespace around the mode before it parses and writes it, so the manifest and the reply carry the bare value. `get_global_inputs` is a read tool: a TA of the course reads the global inputs through the read gate, not the instructor-level write gate. No behaviour changes.
