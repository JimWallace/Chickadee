### Changed

- **Tests for APIServer mutation survivors (batch 86).** New tests pin how the editor's CSP hash derivation reads a `<script>` tag's `type` attribute (case, quotes, whitespace), how it walks the vendored tree (hidden folders, non-HTML files, an unreadable entry, sorted output), and that the runner wasm middleware replaces the static-file headers instead of adding to them, only under `/runner-wasm/`. No behaviour changes.
