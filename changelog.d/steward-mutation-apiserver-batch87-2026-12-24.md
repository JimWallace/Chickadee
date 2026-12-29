### Changed

- **Tests for APIServer mutation survivors (batch 87).** New tests check the OIDC ID token claims and the MCP access token claims. A claim lookup reads each declared claim and keeps only undeclared string claims as extras, an encoded token keeps every claim, an issue time at the clock-skew limit is accepted and one second later is refused, and an empty expected nonce is refused. An MCP token's scopes drop empty parts and are empty without a `scope` claim, and the client and agent names use their snake-case claim names. No behaviour changes.
