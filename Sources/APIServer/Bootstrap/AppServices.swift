// APIServer/Bootstrap/AppServices.swift
//
// Database configuration + migrations, lifecycle handlers, optional
// BrightSpace grade-sync wiring, and SSO config-validation warnings.
// Anything that wires up background services or schedules work goes
// here.
//
// Extracted from configure(_:) in #496.

import Core
import Fluent
import Vapor

func bootstrapAppServices(_ app: Application, appConfig: AppConfig) async throws {
    configureDatabase(app, settings: appConfig.database)
    registerMigrations(on: app)

    // Stop on a database restored from v0.4.200 or earlier: this build cannot
    // bring it up to date (#2282).
    try refuseLegacyMigrationNamespace(on: app)

    try await app.autoMigrate()
    // Statement timing for the admin MCP tool get_query_stats. Creates the
    // extension only when the operator loaded the library; otherwise nothing.
    await QueryStatistics.enableIfPreloaded(on: app.db, logger: app.logger)
    // The admin Overview's Database card: read the database configuration
    // and record a change since the last boot (an upgrade, say) with one
    // audit entry. After the line above, which can load pg_stat_statements.
    // Never throws; a failed read only leaves its field unavailable.
    _ = await DatabaseProfileService.snapshot(app: app)
    // Retention for the diagnostics tables, worker nonces, browser
    // diagnostics (90 days, #2900) and login attempts:
    // leased sweeps, not work inside a student's or a runner's request (#1924).
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.diagnosticsPruneMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.workerNonceReaperMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.clientDiagnosticsReaperMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.loginAttemptReaperMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.assignmentDeadlineMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.stuckSubmissionReaperMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.achievementEvaluationMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.sessionReaperMonitor })
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.userActivityEventReaperMonitor })
    let auditLogMaxAge = TimeInterval(appConfig.diagnostics.auditLogRetentionDays) * 86_400
    app.lifecycle.use(
        PeriodicSweepLifecycleHandler { $0.auditLogReaperMonitor(maxAge: auditLogMaxAge) }
    )
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.dataExportReaperMonitor })
    // Cancel and await in-flight export generation before Fluent closes the
    // databases, so no generation task outlives the application (#1700).
    app.lifecycle.use(DataExportDrainLifecycleHandler())
    // The same for the work the server starts and does not wait for: a
    // "Sync now" grade push, logout token revocation, OIDC discovery (#1923).
    app.backgroundWork = BackgroundWork()
    app.lifecycle.use(BackgroundWorkDrainLifecycleHandler())
    // Release the runner polls the server holds, before Vapor waits for
    // in-flight requests, and stop the pending-work watcher before Fluent
    // closes the database.
    app.lifecycle.use(PendingWorkSignalLifecycleHandler())
    // Unstick personal-data exports orphaned in `pending` by a restart mid-
    // generation, so the account page's status poll can resolve (#557).
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.staleDataExportReaperMonitor })
    // LTI grades through AGS. Its queue stays empty unless a course chose AGS.
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.ltiGradeSyncMonitor })
    // The LTI single-use rows (login states, deep-link tickets) are written on
    // every launch and never deleted in-flow.
    app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.ltiRecordReaperMonitor })
    app.lifecycle.use(ServerHealthAlertLifecycleHandler())

    // The browser grading kernel's module inventory, used to reject an authoring
    // write whose imports the fixed environment cannot satisfy. Absent in a
    // checkout without the vendored kernel bytes, in which case the check is
    // skipped rather than failing every write (see KernelEnvironment).
    app.kernelEnvironments = KernelEnvironments.load(
        publicDirectory: app.directory.publicDirectory)
    // Each vendored kernel's boot files, for the cold-load telemetry and the
    // dashboard's cache warm (KernelAssetList). Absent bytes mean no list,
    // and the pages then render neither.
    app.kernelAssetLists = KernelAssetLists.load(publicDirectory: app.directory.publicDirectory)
    for language in AssignmentLanguage.allCases where app.kernelAssetLists?[language] == nil {
        if case .notebookKernel = language.editorSupport {
            app.logger.notice(
                "No kernel boot file list for \(language.rawValue): its notebook pages measure no cold loads and warm no cache."
            )
        }
    }
    for language in AssignmentLanguage.allCases where app.kernelEnvironments?[language] == nil {
        app.logger.notice(
            """
            Browser-grading import check disabled for \(language.rawValue): no vendored kernel \
            inventory. Authoring writes will not be checked against its package set.
            """)
    }

    // MCP OAuth table cleanup (only when the MCP endpoint is mounted — grants
    // and codes exist in read_only mode too).
    if appConfig.mcp.mode.isMounted {
        app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.mcpOAuthReaperMonitor })
    }

    // BrightSpace grade sync. Registered whenever the deployment app creds
    // (URL/App ID/App Key) are present; the user key may come from env or be
    // supplied later via the admin authorize flow (the sweep re-reads the
    // client each cycle, so authorization takes effect without a restart).
    if let bsApp = appConfig.brightspaceApp {
        app.brightSpaceAppCredentials = bsApp
        // Resolve the active identity now (migrations have run): a stored
        // (authorized) key wins, else an env-provided full config.
        let resolved: BrightSpaceSyncConfig?
        do {
            resolved = try await BrightSpaceCredentialStore.resolveSyncConfig(
                app: bsApp, envConfig: appConfig.brightspace, on: app.db)
        } catch {
            app.logger.warning(
                "BrightSpace: failed to load stored credential at startup: \(error.localizedDescription); falling back to env"
            )
            resolved = appConfig.brightspace
        }
        if let resolved {
            app.brightSpaceSyncConfig = resolved
            app.brightSpaceClient = BrightSpaceAPIClient(config: resolved)
            app.logger.info("BrightSpace grade sync enabled (org unit IDs configured per-course)")
        } else {
            app.logger.info(
                "BrightSpace configured but not authorized — authorize at /admin/brightspace")
        }
        // One slot for the periodic sweep and the manual "Sync now" sweep.
        app.brightSpaceGradeSyncSlot = BrightSpaceGradeSyncSlot()
        app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.brightSpaceGradeSyncMonitor })
        app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.learnRosterReadinessMonitor })
        app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.learnGroupSyncMonitor })
        // The daily read of each LEARN-synced set's lab times from UW's
        // Schedule of Classes (docs/lab-groups.md, "Lab times").
        app.lifecycle.use(PeriodicSweepLifecycleHandler { $0.labScheduleRefreshMonitor })
    }

    if appConfig.auth.mode != .local {
        logSSOConfigWarnings(app: app, appConfig: appConfig)
    }
}

private func logSSOConfigWarnings(app: Application, appConfig: AppConfig) {
    let authMode = appConfig.auth.mode
    let nonSSOModesEnabled = appConfig.auth.nonSSOModesEnabled
    if !nonSSOModesEnabled {
        app.logger.info(
            "Default auth mode is SSO. Set ENABLE_NON_SSO_AUTH_MODES=true to allow local/dual AUTH_MODE values."
        )
    }
    if let requestedAuthMode = appConfig.auth.requestedMode,
        requestedAuthMode != .sso,
        !nonSSOModesEnabled
    {
        app.logger.warning(
            "AUTH_MODE=\(requestedAuthMode.rawValue) ignored because ENABLE_NON_SSO_AUTH_MODES is not enabled; using sso."
        )
    }
    let securityConfiguration = appConfig.security
    if securityConfiguration.publicBaseURL == nil {
        app.logger.warning("AUTH_MODE is \(authMode.rawValue), but PUBLIC_BASE_URL is not set.")
    } else if securityConfiguration.publicBaseURL?.scheme?.lowercased() != "https" {
        let configured = securityConfiguration.publicBaseURL?.absoluteString ?? "(unset)"
        app.logger.warning("AUTH_MODE is \(authMode.rawValue), but PUBLIC_BASE_URL is not https: \(configured)")
    }
    if !securityConfiguration.sessionCookieSecure {
        app.logger.warning("AUTH_MODE is \(authMode.rawValue), but session cookies are not marked Secure.")
    }
    if appConfig.oidc.clientID == nil {
        app.logger.warning("AUTH_MODE is \(authMode.rawValue), but OIDC_CLIENT_ID is not set.")
    }
    if appConfig.oidc.clientSecret == nil {
        app.logger.warning("AUTH_MODE is \(authMode.rawValue), but OIDC_CLIENT_SECRET is not set.")
    }
}
