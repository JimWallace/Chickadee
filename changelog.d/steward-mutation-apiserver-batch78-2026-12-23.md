### Changed

- **Tests for APIServer mutation survivors (batch 78).** New tests check the JSON column encoding and the async middleware group. The stored text sorts the keys of a type that declares them out of order, keeps text outside ASCII as UTF-8, stays compact with slashes escaped, and is an empty array for a value that does not encode. A member of a middleware group that passes on a new request gives that request to the later members and to the handler, as it does when each member is registered alone. No behaviour changes.
