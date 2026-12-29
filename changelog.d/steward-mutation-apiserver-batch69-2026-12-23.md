### Changed

- **Tests for APIServer mutation survivors (batch 69).** New tests check how the GitHub App permissions are read and how the account-link request is made. The App is read with a JWT that the App's own key signed for the App's own ID. A read that GitHub refuses gives no permissions and is logged as a warning with its error. The link callback drops every trailing slash of the base URL and keeps its path, an empty base URL gives no callback, and the authorize page is an HTTPS page. No behaviour changes.
