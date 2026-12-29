### Changed

- **Tests for APIServer mutation survivors (batch 127).** New tests check the Schedule of Classes fetcher and its bundled intermediate certificate. The fetcher refuses an address off the Schedule of Classes host before any connection. Its client follows no redirect, sets a connect and a read timeout, uses the outbound proxy only when one is set, adds the bundled intermediate to the system trust roots without replacing them, and keeps full verification. The bundled PEM is one certificate with the fingerprint and end of validity that its header names. No behaviour changes.
