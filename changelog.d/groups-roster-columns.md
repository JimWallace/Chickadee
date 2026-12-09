### Fixed

- **Groups tab lab rosters use the full width.** The groups table declared no
  column widths, so its fixed layout split the row into equal thirds and the
  roster was squeezed into the middle one, breaking usernames mid-word. The
  table now sizes its columns as the other list tables do, and the nested
  roster no longer inherits the row's break-anywhere wrapping. The MCP tab,
  Datasets, a dataset's "Attached to" list and the course Data page had the
  same missing column widths and are fixed too.

### Removed

- **Student numbers on the lab rosters.** The Groups tab no longer shows a
  student number column. No staff page shows one; a student sees their own
  on the Account page.
