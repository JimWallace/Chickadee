### Changed

- **Tests for APIServer mutation survivors (batch 120).** New tests check the leaderboard repair queue and the CSRF token retrieval. A repair asked for while another repair runs is scheduled again, a failed repair leaves its retry to a repair asked for while it ran, and a queue made with no delays waits the default delays. Each header name that the CSRF package accepted carries the token, another header name does not, and a request with no token logs one `csrf_token_missing` warning with the method, the path, the content type and the content length. No behaviour changes.
