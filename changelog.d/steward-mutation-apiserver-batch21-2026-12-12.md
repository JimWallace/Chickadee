### Changed

- **Tests for APIServer mutation survivors (batch 21).** New tests pin that the support-file SSRF guard needs every octet of each blocked IPv4 range, embeds an IPv4 address only under `::ffff:0:0/96`, strips only a matched pair of brackets, and logs a refusal with the address in its `ip` metadata. They also pin that a pending student who signs in joins only an active group of a LEARN-synced set where they have no group yet. No behaviour changes.
