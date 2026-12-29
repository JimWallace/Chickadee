### Changed

- **Mutation batch 152: the MCP configuration.** New tests in `MCPConfigTests` pin how `MCPConfig.fromEnvironment` reads each of its 13 variables, the default of each field when no variable is set (the signing key goes in the work directory), the floor of 1 on the three OAuth limits, and the fallback for a value that does not parse. A new test pins that the memberwise init keeps each argument and that its defaults match the documented values. No product code changed.
