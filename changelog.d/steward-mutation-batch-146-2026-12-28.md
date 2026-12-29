### Changed

- **Mutation batch 146: the LTI platform key cache and the MCP token authority.** New tests in `LTIPlatformKeyCacheTests` pin the end of a key set's lifetime, a refetch exactly at the floor, a changed key-set URL, and the live fetch against a local server (a refused answer and a body over the cap each give their own `LTIServiceError`). New tests in `MCPTokenAuthorityTests` pin the `kid` in the token header, a JWK that alone verifies a minted token, and the times, scope order and attribution that `mint` writes. No product code changed.
