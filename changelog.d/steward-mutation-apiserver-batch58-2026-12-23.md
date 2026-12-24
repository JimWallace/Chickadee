### Changed

- **Tests for APIServer mutation survivors (batch 58).** New tests check the CSRF middleware and the session idle timeout. HEAD and OPTIONS requests need no CSRF token. Each token has a new 16-digit salt and a 64-digit digest, and a token that is shorter or longer than the real token is refused. An idle browser request destroys the stored session, sets the re-authentication marker (`Secure` when the session cookie is) and writes one audit row with the user and both durations. A negative timeout disables the gate. No behaviour changes.
