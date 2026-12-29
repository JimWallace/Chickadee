### Changed

- **Tests for APIServer mutation survivors (batch 117).** New tests check the audit-log reaper and the data-export retention reaper. A `maxAge` of zero or less deletes nothing, the cutoff is exclusive, the audit log keeps 90 days by default and an export 72 hours, the audit-log monitor sweeps with the `maxAge` it was given, and each hourly monitor holds a two-hour leader lease. The audit-log sweep logs its cutoff, and the export sweep logs the number of rows it removed, warns with the path of a zip it could not delete, and logs nothing when no row expired. No behaviour changes.
