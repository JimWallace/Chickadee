// swift-tools-version:6.4
import PackageDescription

let strictWarnings: [SwiftSetting] = [.treatAllWarnings(as: .error)]

// Upcoming language features that every target uses now. Each one is the
// default in a future language mode.
//
// - ExistentialAny: an existential type is written `any P`.
// - MemberImportVisibility: a file uses only the members of the modules that
//   it imports itself, not those that another file imports.
// - InternalImportsByDefault: an `import` is internal. A file whose public API
//   shows a type from another module writes `public import`.
// - InferIsolatedConformances: a conformance of an actor-isolated type has that
//   isolation.
// - ImmutableWeakCaptures: a `weak` capture is a `let`.
let sourceSettings: [SwiftSetting] =
    strictWarnings + [
        .enableUpcomingFeature("ExistentialAny"),
        .enableUpcomingFeature("MemberImportVisibility"),
        .enableUpcomingFeature("InternalImportsByDefault"),
        .enableUpcomingFeature("InferIsolatedConformances"),
        .enableUpcomingFeature("ImmutableWeakCaptures"),
        // Strict memory safety (SE-0458): each unsafe construct needs an
        // explicit `unsafe` mark, and `strictWarnings` makes a missing mark a
        // build error.
        .strictMemorySafety(),
    ]

let package = Package(
    name: "Chickadee",
    platforms: [
        // Vapor 5 requires macOS 26.2 (docs/vapor-5-migration.md). The floor is
        // 27.0 because the worker uses `withTaskCancellationShield`, which the
        // Darwin standard library ships from macOS 27. Linux is not affected.
        .macOS("27.0")
    ],
    products: [
        // Exposed so the wasm bridge sub-package (wasm/) can depend on the pure
        // extraction logic without pulling in the rest of Chickadee.
        .library(name: "RunnerCore", targets: ["RunnerCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", from: "4.121.4"),
        .package(url: "https://github.com/vapor/fluent.git", from: "4.13.0"),
        .package(url: "https://github.com/vapor/fluent-postgres-driver.git", from: "2.12.0"),
        // Every web page is an Elementary view (docs/elementary-spike.md).
        // Pre-1.0, so pinned to the minor.
        .package(url: "https://github.com/elementary-swift/elementary.git", .upToNextMinor(from: "0.9.0")),
        .package(url: "https://github.com/vapor/jwt.git", from: "5.1.2"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.0.3"),
        // Already in the resolved graph transitively via Vapor; declared
        // explicitly so the MCP support-file fetcher can build a dedicated,
        // no-redirect HTTPClient (the shared Vapor client follows redirects).
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.34.0"),
        // Already in the resolved graph via Vapor; declared explicitly so
        // `runBlocking` can reach NIO's shared blocking thread pool without an
        // event loop. Vapor 5 removes event loops and stops re-exporting NIO
        // (docs/vapor-5-migration.md).
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.104.0"),
        // Already in the resolved graph via AsyncHTTPClient; declared
        // explicitly so the Schedule of Classes fetcher can add one bundled
        // intermediate certificate to its trust roots (docs/lab-groups.md,
        // "Lab times").
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.8"),
        // Configuration reads go through its `ConfigReader`, the type Vapor 5's
        // `Application` takes (docs/vapor-5-migration.md). The default traits
        // are kept off: only the environment-variable provider is used.
        .package(url: "https://github.com/apple/swift-configuration.git", from: "1.2.2", traits: []),
        // SwiftLint via SimplyDanny's plugin distribution: ships a pre-built
        // binary so CI / fresh checkouts don't pay a SwiftLint-from-source build.
        // Invoked on demand via `scripts/swiftlint.sh`; no `plugins:` entry on
        // any target, so `swift build` / `swift test` are unaffected.
        // Test-only: the official MCP SDK's client drives our hand-written MCP
        // server in APITests, as a second implementation to check it against.
        // The server does not use it (docs/mcp-swift-sdk.md says why, and when
        // to decide again).
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.64.0"),
        // The worker's one subprocess-launch primitive. Replaces a hand-rolled
        // fork()/execve()/waitpid() path that existed because Foundation's
        // Process deadlocked forking from the multithreaded daemon (issue
        // #1139); Subprocess spawns without that hazard and is CI-tested on the
        // distributions the runner ships on.
        //
        // Releases before 1.0.1 hang on glibc 2.41+ (swiftlang/swift-subprocess#375,
        // docs/ci-flakiness.md Family 6); do not lower this floor.
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2"),
        // Subprocess speaks `FilePath` at its API boundary. Already in the
        // resolved graph as its dependency; declared explicitly because a
        // target may only import what it declares.
        .package(url: "https://github.com/apple/swift-system.git", from: "1.5.0"),
    ],
    targets: [
        // MARK: - Runner core
        //
        // Dependency-free (Swift stdlib only) so it can compile to wasm32 and be
        // shared by the native worker AND the browser runner via a JS bridge.
        // The substrate-free home for grading logic shared across runners:
        // notebook extraction, script classification, output interpretation
        // and the suite-execution loop.
        .target(
            name: "RunnerCore",
            path: "Sources/RunnerCore",
            swiftSettings: sourceSettings
        ),

        // MARK: - Core library
        .target(
            name: "Core",
            dependencies: [
                .target(name: "RunnerCore"),
                .product(name: "Crypto", package: "swift-crypto"),
                // Every zip/unzip spawn runs here. Replaces Foundation's
                // Process, whose concurrent-spawn races needed a process-wide
                // lock and an EFAULT retry to contain.
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ],
            path: "Sources/Core",
            exclude: ["README.md"],
            swiftSettings: sourceSettings
        ),

        // MARK: - API Server library
        //
        // The bulk of the server lives in this library so tests (and any
        // future consumers) don't need to depend on an executable target.
        // Executable-target deps force every `swift test` to relink the
        // binary; routing the test target through this library removes
        // that cost.
        .target(
            name: "APIServer",
            dependencies: [
                .target(name: "Core"),
                .product(name: "Vapor", package: "vapor"),
                .product(name: "Fluent", package: "fluent"),
                .product(name: "FluentPostgresDriver", package: "fluent-postgres-driver"),
                .product(name: "Elementary", package: "elementary"),
                .product(name: "JWT", package: "jwt"),
                // RSA key generation for the LTI 1.3 tool key; JWTKit can
                // load an RSA key but cannot create one.
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Configuration", package: "swift-configuration"),
                // The server's own interpreter spawn (PersonalizationEvaluator)
                // runs from the multithreaded Vapor process — the shape
                // Foundation's Process deadlocked in (#1139), which is why the
                // runner already spawns through Subprocess.
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ],
            path: "Sources/APIServer",
            exclude: ["README.md", "CLAUDE.md", "MCP/CLAUDE.md", "Views/CLAUDE.md"],
            swiftSettings: sourceSettings
        ),

        // MARK: - API Server executable (thin wrapper)
        //
        // Just calls `runAPIServer()` from the APIServer library.  The
        // executable name is preserved (`chickadee-server`) so deploy
        // scripts and Dockerfiles continue to find the binary at
        // `.build/release/chickadee-server`.
        .executableTarget(
            name: "chickadee-server",
            dependencies: [
                .target(name: "APIServer"),
                .target(name: "CProcessHardening"),
            ],
            path: "Sources/chickadee-server",
            swiftSettings: sourceSettings
        ),

        // MARK: - Process hardening (C)
        //
        // One call both executables make at start, so a child process of the
        // same user cannot read their environment through /proc. C because
        // prctl(2) is variadic, and Swift does not import variadic C functions.
        .target(
            name: "CProcessHardening",
            path: "Sources/CProcessHardening"
        ),

        // MARK: - Worker executable
        .executableTarget(
            name: "chickadee-runner",
            dependencies: [
                .target(name: "Core"),
                .target(name: "RunnerCore"),
                .target(name: "CProcessHardening"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ],
            path: "Sources/Worker",
            exclude: ["README.md", "CLAUDE.md"],
            swiftSettings: sourceSettings,
            // Compiles Tools/runner-support/* into the binary. Replaces 2,223
            // lines of hand-typed string literals that mirrored those files;
            // see the plugin for why this is codegen and not `resources:`.
            plugins: [.plugin(name: "EmbedRunnerSupport")]
        ),

        // MARK: - Load test executable
        //
        // Simulates deadline traffic on the server's hot paths (runner polls,
        // result-view status polls) and reports the latency. A development
        // tool: it ships in no image. See docs/load-testing.md.
        .executableTarget(
            name: "chickadee-loadtest",
            dependencies: [
                .target(name: "Core"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ],
            path: "Sources/LoadTest",
            swiftSettings: sourceSettings
        ),

        // MARK: - Build-tool plugins
        .plugin(
            name: "EmbedRunnerSupport",
            capability: .buildTool(),
            path: "Plugins/EmbedRunnerSupport"
        ),

        // MARK: - Shared test support
        //
        // Test-only infrastructure that more than one test target needs. It is
        // a plain `.target` rather than a `.testTarget` because SwiftPM test
        // targets cannot depend on one another, and it lives under `Tests/`
        // rather than `Sources/` because nothing here ships: `WedgeWatchdog`
        // aborts the process on a stall, which is diagnosis for CI and would
        // be a liability in the server or the runner.
        //
        // The alternative shapes were both worse. Copying the file into each
        // test target is the drift class this repo keeps paying for. Sharing
        // via `path:`/`sources:` cannot work: SwiftPM assigns each source file
        // to exactly one target, so the shared directory can appear in only
        // one `sources:` list — the only way to fake it is a symlink, which
        // compiles two independent copies of the type while reading in review
        // as one file.
        .target(
            name: "ChickadeeTestSupport",
            dependencies: [
                // The one spawn primitive the test suites share. Replaces the
                // hand-rolled Foundation Process spawns that made 21 of
                // APITests' files both spawn a process and name a real
                // interpreter — the subprocess-storm lead Family 5 still
                // carries in docs/ci-flakiness.md.
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
            ],
            path: "Tests/TestSupport",
            swiftSettings: sourceSettings
        ),

        // MARK: - Tests
        .testTarget(
            name: "CoreTests",
            dependencies: [
                .target(name: "Core"),
                .target(name: "ChickadeeTestSupport"),
            ],
            path: "Tests/CoreTests",
            swiftSettings: sourceSettings
        ),
        .testTarget(
            name: "APITests",
            dependencies: [
                .target(name: "APIServer"),
                .target(name: "ChickadeeTestSupport"),
                .product(name: "VaporTesting", package: "vapor"),
                .product(name: "FluentPostgresDriver", package: "fluent-postgres-driver"),
                .product(name: "Elementary", package: "elementary"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "MCP", package: "swift-sdk"),
                // LiveMCPServer asks the kernel for a free loopback port before
                // the app is built, because the MCP host allowlist names it.
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            path: "Tests/APITests",
            swiftSettings: sourceSettings
        ),
        .testTarget(
            name: "LoadTestTests",
            dependencies: [
                .target(name: "chickadee-loadtest"),
                .target(name: "Core"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ],
            path: "Tests/LoadTestTests",
            swiftSettings: sourceSettings
        ),
        .testTarget(
            name: "WorkerTests",
            dependencies: [
                .target(name: "chickadee-runner"),
                .target(name: "RunnerCore"),
                .target(name: "CProcessHardening"),
                .target(name: "ChickadeeTestSupport"),
                // LocalHTTPTestServer launches its servers through
                // Subprocess, like the runner (docs/ci-flakiness.md Family 6).
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            path: "Tests/WorkerTests",
            swiftSettings: sourceSettings
        ),
    ]
)
