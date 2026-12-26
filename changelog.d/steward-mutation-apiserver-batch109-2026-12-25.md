### Changed

- **Tests for APIServer mutation survivors (batch 109).** New tests check the avatar store and the BrightSpace app credentials. A spec or handle save that fails returns the bird or handle already stored, a redraw retries after a lost race, and the handle, staff and roster reads use only the asked users. The app credentials remove the trailing slash and default the debounce to 90 seconds, a partial `PagingInfo` ends a Valence list, and an undecodable path is signed as it is. No behaviour changes.
