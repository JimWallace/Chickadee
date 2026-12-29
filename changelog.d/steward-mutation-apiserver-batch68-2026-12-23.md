### Changed

- **Tests for APIServer mutation survivors (batch 68).** New tests check the LTI tool key and the LTI service-host rule. A generated tool key has a 2048-bit modulus, and `verify` accepts the key's own unexpired token and refuses a token that another key signed or that has expired. A URL with an empty host has no host, the scheme is compared without case, and plain `http` is accepted on each registered loopback address. No behaviour changes.
