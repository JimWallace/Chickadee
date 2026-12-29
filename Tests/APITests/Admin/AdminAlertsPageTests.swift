// Tests/APITests/Admin/AdminAlertsPageTests.swift
//
// The Health Alerts admin page.

import Elementary
import Testing
import VaporTesting

@testable import APIServer

@Suite(.serialized, .timeLimit(.minutes(2))) final class AdminAlertsPageTests {
    let app: Application

    init() async throws {
        app = try await makeTestApp(prefix: "chickadee-admin-alerts-page")
    }

    /// A bare `?ok=` or `?error=` draws no banner. The Elementary port of the
    /// admin pages fixed an empty banner here (changelog.d/elementary-batch-2.md).
    @Test func anEmptyFlashValueDrawsNoBanner() async throws {
        try await withApp(app) { app in
            let cookie = try await loginAsAdmin("alerts_page_admin", on: app)
            let empty = try await getHTML("/admin/alerts?ok=&error=", cookie: cookie, on: app)
            #expect(!empty.contains("flash flash-success"))
            #expect(!empty.contains("flash flash-error"))
            let saved = try await getHTML("/admin/alerts?ok=Webhook%20saved.", cookie: cookie, on: app)
            #expect(saved.contains("Webhook saved."))
            #expect(saved.contains("flash flash-success"))
        }
    }

    /// With alerting off no rule is evaluated, so a quiet rule reads a
    /// neutral "Not checked", not a green "OK" (UI audit #3424, finding 6).
    @Test(arguments: [true, false])
    func aQuietRuleIsOKOnlyWhenAlertingIsOn(enabled: Bool) async throws {
        // `withApp` shuts down the app that `init` made; the render needs none.
        try await withApp(app) { _ in
            let rule = AdminAlertsRuleRow(
                rule: "queue_depth", humanReadable: "Queue backed up", isFiring: false, lastFiredAt: nil,
                thresholdText: "more than 50 pending")
            let html = AlertsPage(
                page: ElementaryPageFixtures.page(currentUser: ElementaryPageFixtures.signedInAdmin),
                enabled: enabled, webhookURL: "", webhookURLFromEnvironment: false, rules: [rule],
                webhookDisplay: "Not set", lastDelivery: nil, firingDays: []
            ).render()
            #expect(html.contains(#"<span class="tier tier-open">OK</span>"#) == enabled)
            #expect(html.contains(#"<span class="tier">Not checked</span>"#) == !enabled)
            #expect(html.contains(#"data-kind="ok""#) == enabled)
        }
    }
}
