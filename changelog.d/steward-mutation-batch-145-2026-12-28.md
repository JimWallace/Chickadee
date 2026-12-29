### Changed

- **Mutation batch 145: the Python unordered-equality blocks.** Two tests in `PatternFamilyRendererTests` pin the parts of a generated `unorderedEquality` script that the golden does not reach: the order of the per-student preamble, the section and family variables and the arguments, a per-student `expected`, and the comment for a function with no arguments. No product code changed.
