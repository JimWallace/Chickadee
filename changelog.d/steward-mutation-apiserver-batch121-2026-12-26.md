### Changed

- **Tests for APIServer mutation survivors (batch 121).** New tests check the outbound reachability store and one page of the admin People list. The store keeps the newest 200 attempts, counts an attempt at the edge of the window, names a destination only for a failure inside the window, and keeps the newest success whatever its age. Two usernames that differ only in case keep the order of the username column, shows a search that matches nobody as one empty page, gives the positions of the last page, and reads a backslash in a search as text. No behaviour changes.
