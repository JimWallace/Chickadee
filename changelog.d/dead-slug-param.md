### Removed

- **Unused slug-allocator parameter.** `uniqueAssignmentSlug` no longer takes
  `excludingAssignmentID`. No caller sent it, so the filter behind it never ran.
