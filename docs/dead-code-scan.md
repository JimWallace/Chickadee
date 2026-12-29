# The weekly dead-code scan

`.github/workflows/dead-code.yml` runs Periphery Pro every Sunday. Periphery
lists the Swift declarations that nothing uses. The job is a report. No result
fails it.

The weekly dead-code review reads the report. That review runs on Sunday
nights in the nightly steward, a Claude Code scheduled task on the
maintainer's machine (`Tools/maintenance/dead-code-review.md`). CI runs no model (root
`CLAUDE.md`, "Subagents and Hooks"), so the review does not run in CI.

## What the job does

1. It installs Periphery Pro from the pinned release zip and checks the zip's
   SHA-256.
2. It builds the package and its tests from source with
   `--enable-index-store`, under `--build-system native`. The index stays at
   SwiftPM's default path under the bin path. Do not move it with
   `-index-store-path`: on Linux, SwiftPM test discovery reads the index at
   that default path, and the build then fails.
3. It scans that index four times, with no new build. The first three scans
   write `agent-prompt`, `json` and `github-markdown`. The fourth writes
   `json` again with `--exclude-tests` (`results-without-tests.json`).
4. It uploads the four files as the `dead-code-report` artifact, and puts the
   Markdown table in the job summary.

The scan runs on Linux because a few files have Linux-only code under
`#if os(Linux)`. A macOS scan does not compile that code, so it reports what
only that code uses as unused. The trial scan on macOS reported
`sandboxOwnProcessCount` for this reason.

The job builds from source because Periphery reads the compiler's index store.
The shared `.build` cache has no index store, and a cache hit does not
recompile.

## The options in `.periphery.yml`

- `retain_codable_properties` and `retain_assign_only_properties` are on. The
  JSON encoder reads the fields of a Vapor `Content` type, and Periphery does
  not see that read. In the first trial scan, 201 of 338 results were this
  noise.
- `retain_public` is off. The package builds three executables, and the tests
  import every module, so an unused `public` declaration is dead code.

## Results that are not dead code

Periphery does not see every use. Do not remove a result in these groups. When
a result is not dead code, add it to a baseline instead (see below).

- **`CodingKeys` enums.** Synthesized `Codable` conformance uses them.
- **Fluent model properties** (`@Field`, `@OptionalField`, `@Timestamp`,
  `@Parent`, `@Children` and the other property wrappers). Fluent reads them
  by reflection. The gamification fields are in the schema on purpose (root
  `CLAUDE.md`, "Key Design Decisions").
- **Migrations.** Fluent runs them by registration.
- **Wire-format fields.** The fields in `Tests/Fixtures/output-contract.json`
  and in the MCP output schemas are read outside Swift.
- **RunnerCore declarations that only `wasm/` uses.** `wasm/` is a separate
  Swift package that imports RunnerCore for the browser grader. The scan
  builds only the root package, so it does not see those uses. Search `wasm/`
  before you remove a RunnerCore result.
- **Test seams.** A declaration whose doc comment says that tests use it.

Parameters that a protocol or a route handler signature requires (for example
an unused `req`) are reported too. They are usually not worth a change.

## Code that only tests use

Periphery counts a use from a test as a use, because the build includes the
tests. The job also writes `results-without-tests.json`, a scan with the test
targets left out. A result in that file that is not in `results.json` is used
only by tests.

Removing such code means editing tests, which needs the maintainer's approval.
So the weekly review does not touch it. The audit rotation
(`Tools/maintenance/audit-rotation.md`) does, on the third Saturday night of
the month. It sorts the list into test
seams to keep and code to remove. Then it files the list as one issue labelled
`dead-code` for the maintainer.

## Baselines

A baseline records accepted results, so that later scans do not report them
again. Periphery matches an entry by module, enclosing type and name, not by
file or line (the file stores each declaration's USR). A rename makes a new
result. See https://periphery.pro/docs/baselines.

The baseline is `.periphery-baseline.json`, and `baseline:` in `.periphery.yml`
points at it, so every scan in the job, the one without tests included, leaves
those results out. It holds the 83 results of the 2026-12-06 scan that the
review kept: Fluent properties, `CodingKeys` enums, parameters that a protocol
or a route signature requires, the pattern-family renderer parameters (#3279)
and four test declarations.

Do not write the file by hand. Each scan writes `baseline.json` into the
`dead-code-report` artifact, from the same scan as `results.json`. To accept a
new result, run the job, check that the artifact's `baseline.json` adds only
the results you accept, and commit it as `.periphery-baseline.json`. A local
scan cannot write it: it needs a Periphery Pro sign-in, and a macOS scan does
not compile the Linux-only code.

## Updating Periphery

Periphery Pro is in beta. The job pins one release by version and by the
SHA-256 of its `linux_x86_64` zip. To update it, change `PERIPHERY_VERSION` and
`PERIPHERY_SHA256` in the workflow together.

The releases are at https://github.com/periphery-pro/cli-releases/releases.
To get the hash, download the zip and hash it. For example, for
`1.0.0.beta.9`:

```bash
gh release download 1.0.0.beta.9 -R periphery-pro/cli-releases -p periphery-cli_1.0.0.beta.9_linux_x86_64.zip
```

```bash
shasum -a 256 periphery-cli_1.0.0.beta.9_linux_x86_64.zip
```

## The token

The scan needs a Periphery account. In CI it reads the `PERIPHERY_TOKEN`
repository secret. Only the `Scan` step gets it. To replace the token, create a
new one at https://periphery.pro/account and set the secret again. The command
asks for the value, so the value does not go into the shell history:

```bash
gh secret set PERIPHERY_TOKEN
```

To scan on a Mac, install Periphery Pro with Homebrew and sign in with
`periphery auth login`. The open-source `periphery` formula is a different
program, and it conflicts with Pro.
