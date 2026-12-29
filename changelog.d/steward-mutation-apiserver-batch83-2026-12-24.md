### Changed

- **Tests for APIServer mutation survivors (batch 83).** New tests check the webhook signature and the repository name parser of the GitHub integration. The signature header matches the example in the GitHub documentation. An empty secret, a prefix other than `sha256=` and a MAC of the wrong length are refused. The repository name accepts an `http://` URL, a URL in upper case, a `.GIT` suffix and a name of 100 characters, and it refuses a doubled URL prefix, an empty name, a non-ASCII letter and a name of 101 characters. No behaviour changes.
