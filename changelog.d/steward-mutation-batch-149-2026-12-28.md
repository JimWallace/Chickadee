### Changed

- **Mutation batch 149: the `get_server_info` language capabilities.** Three tests in `MCPLanguageCoverageTests` pin the parts of each language's capability entry that no test read: the source extension, the interpreter, expression and `null` support, the sorted script extensions and kind lists, the exclusion reasons, and the language order. No product code changed.
