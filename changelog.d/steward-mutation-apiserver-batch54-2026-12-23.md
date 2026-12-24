### Changed

- **Tests for APIServer mutation survivors (batch 54).** New tests check the outbound proxy setting. A proxy address with a port and an empty host is refused. A trailing newline in `OUTBOUND_HTTP_PROXY` is trimmed before the address is parsed. No behaviour changes.
