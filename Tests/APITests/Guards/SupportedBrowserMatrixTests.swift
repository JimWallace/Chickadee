import Testing

@testable import APIServer

/// `SupportedBrowserMatrix` decides whether a browser is at/above Chickadee's
/// supported floor (modeled on D2L Brightspace's matrix, simplified to
/// supported / unsupported — we never block). Detection is conservative: only a
/// confidently-identified below-floor browser is `.unsupported`; an unknown or
/// unparseable UA is `.unknown` (no warning), since the runtime probe + grading
/// failover are the real safety net.
@Suite struct SupportedBrowserMatrixTests {

    // MARK: - Supported (at or above the floor)

    @Test(arguments: [
        // Desktop Chrome above floor (149 ≥ 140).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36",
        // Chrome exactly at the floor (140).
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36",
        // Desktop Edge above floor (Edg/149) — checked before Chrome/.
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36 Edg/149.0.0.0",
        // Desktop Firefox at floor (143).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:143.0) Gecko/20100101 Firefox/143.0",
        // Desktop Safari, current (Version/26).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
        // iOS Safari, current (Version/26).
        "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1",
        // Safari is floorless: the versions production telemetry showed working
        // on the xeus editor's WebKit service-worker path must never warn.
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15",
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.3 Safari/605.1.15",
        // iOS / iPadOS WebKit is floorless on the same basis (all iOS browsers
        // are WKWebView, so the branded CriOS name still classifies as Safari).
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
        "Mozilla/5.0 (iPad; CPU OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Mobile/15E148 Safari/604.1",
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/149.0.0.0 Mobile/15E148 Safari/604.1",
        // Android Chrome above floor.
        "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Mobile Safari/537.36",
    ])
    func classifiesSupported(_ ua: String) {
        #expect(SupportedBrowserMatrix.assess(userAgent: ua).tier == .supported)
        #expect(SupportedBrowserMatrix.assess(userAgent: ua).tier != .unsupported)
    }

    // MARK: - Unsupported (known engine, below floor)

    @Test(arguments: [
        // Desktop Chrome below floor (139 < 140).
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/139.0.0.0 Safari/537.36",
        // Desktop Edge below floor (Edg/139).
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/139.0.0.0 Safari/537.36 Edg/139.0.0.0",
        // Desktop Firefox below floor (142 < 143).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:142.0) Gecko/20100101 Firefox/142.0",
    ])
    func classifiesUnsupported(_ ua: String) {
        #expect(SupportedBrowserMatrix.assess(userAgent: ua).tier == .unsupported)
        #expect(SupportedBrowserMatrix.assess(userAgent: ua).tier == .unsupported)
    }

    // MARK: - Unknown (don't nag — degrade-safe)

    @Test(arguments: [
        "",
        // No recognized browser engine.
        "curl/8.4.0",
        "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)",
        // The Safari signature needs BOTH tokens. Presto Opera carries
        // `Version/` without `Safari/`, and this WebKit UA carries `Safari/`
        // without `Version/`. A mutation run (batch 14) changed the `&&` to
        // `||` and no test saw it: each UA then read as a supported Safari.
        "Opera/9.80 (Windows NT 6.1; WOW64) Presto/2.12.388 Version/12.18",
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko) Safari/605.1.15",
    ])
    func classifiesUnknown(_ ua: String) {
        #expect(SupportedBrowserMatrix.assess(userAgent: ua).tier == .unknown)
        #expect(SupportedBrowserMatrix.assess(userAgent: ua).tier != .unsupported)
    }

    @Test func absentUserAgentIsUnknown() {
        #expect(SupportedBrowserMatrix.assess(userAgent: nil).tier == .unknown)
        #expect(SupportedBrowserMatrix.assess(userAgent: nil).tier != .unsupported)
    }

    // MARK: - Every iOS device token is WebKit, with or without a Safari signature

    /// An in-app browser on iOS (a WKWebView inside another app) sends no
    /// `Version/` and no `Safari/`, so only the device token marks it as
    /// WebKit, and the major version comes from the `OS ` token. Each device
    /// token must work alone: a mutation run (batch 14) changed one `||` in
    /// the device check to `&&` and no test saw it, because every iOS UA in
    /// the suite also matched the desktop Safari check.
    @Test(arguments: [
        (
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
            17
        ),
        (
            "Mozilla/5.0 (iPad; CPU OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
            18
        ),
        (
            "Mozilla/5.0 (iPod touch; CPU iPhone OS 15_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
            15
        ),
    ])
    func anIOSInAppBrowserIsSafariVersionedByTheOS(_ ua: String, osMajor: Int) {
        let a = SupportedBrowserMatrix.assess(userAgent: ua)
        #expect(a.tier == .supported)
        #expect(a.engine == "Safari")
        #expect(a.majorVersion == osMajor)
    }

    // MARK: - Safari is floorless (no version warning, ever)

    @Test func safariHasNoVersionFloor() {
        // Even an ancient WebKit is never version-warned: the warning was
        // measured to flag a working population (xeus editor, Aug 2026), and a
        // genuinely-broken engine is caught by the runtime probe + failover.
        let a = SupportedBrowserMatrix.assess(
            userAgent:
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/12.1 Safari/605.1.15"
        )
        #expect(a.tier == .supported)
        #expect(a.engine == "Safari")
        #expect(a.majorVersion == 12)
        #expect(a.minimumSupported == nil)
    }

    // MARK: - Assessment detail (for the banner copy + telemetry)

    @Test func reportsEngineVersionAndFloorForAnUnsupportedBrowser() {
        let a = SupportedBrowserMatrix.assess(
            userAgent:
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:142.0) Gecko/20100101 Firefox/142.0"
        )
        #expect(a.tier == .unsupported)
        #expect(a.engine == "Firefox")
        #expect(a.majorVersion == 142)
        #expect(a.minimumSupported == SupportedBrowserMatrix.minimumFirefox)
    }

    @Test func aKnownEngineWithAnUnparseableVersionIsUnknownNotUnsupported() {
        // "Chrome/" present but no numeric version follows → don't nag.
        let a = SupportedBrowserMatrix.assess(
            userAgent: "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/ Safari/537.36")
        #expect(a.tier == .unknown)
        #expect(a.engine == "Chrome")
        #expect(a.majorVersion == nil)
    }
}
