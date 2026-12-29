import Testing

@testable import APIServer

/// `EditorBrowserEngine.isWebKit` decides which engines get the editor's
/// comlink + service-worker transport (WebKit) vs the SharedArrayBuffer path
/// (Blink/Gecko). The classifier must treat every iOS browser as WebKit
/// (WKWebView) while excluding desktop Chrome/Edge/Firefox — whose UAs also
/// contain `AppleWebKit` and `Safari/`.
@Suite struct EditorEngineDetectionTests {

    @Test(arguments: [
        // Desktop Safari (the reported repro: Safari 18.2 / Intel).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15",
        // iOS Safari.
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Mobile/15E148 Safari/604.1",
        // iPadOS Safari.
        "Mozilla/5.0 (iPad; CPU OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Mobile/15E148 Safari/604.1",
        // iOS Chrome (CriOS) — WKWebView, so still WebKit.
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/149.0.0.0 Mobile/15E148 Safari/604.1",
        // iOS Firefox (FxiOS) — WKWebView.
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) FxiOS/130.0 Mobile/15E148 Safari/604.1",
        // iOS Edge (EdgiOS) — WKWebView.
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 EdgiOS/130.0 Mobile/15E148 Safari/604.1",
        // Playwright's WebKit engine (drives the editor-smoke WebKit leg).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
    ])
    func detectsWebKit(_ ua: String) {
        #expect(EditorBrowserEngine.isWebKit(userAgent: ua))
    }

    @Test(arguments: [
        // Desktop Chrome (macOS + Windows).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36",
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36",
        // Desktop Edge.
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36 Edg/149.0.0.0",
        // Desktop Firefox.
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:130.0) Gecko/20100101 Firefox/130.0",
        // Android Chrome (Blink).
        "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Mobile Safari/537.36",
        // Playwright's Chromium engine (drives the editor-smoke Chromium leg).
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) HeadlessChrome/130.0.0.0 Safari/537.36",
    ])
    func excludesNonWebKit(_ ua: String) {
        #expect(!EditorBrowserEngine.isWebKit(userAgent: ua))
    }

    /// An in-app browser on iOS (a WKWebView inside another app) sends no
    /// `Safari/`, so only the device token marks it as WebKit. Each device
    /// token must work alone: a mutation run (batch 14) changed one `||` in
    /// the device check to `&&` and no test saw it, because every iOS UA
    /// above also matched the Safari signature at the end.
    @Test(arguments: [
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
        "Mozilla/5.0 (iPad; CPU OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
        "Mozilla/5.0 (iPod touch; CPU iPhone OS 15_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
    ])
    func everyIOSDeviceTokenIsWebKitWithoutASafariSignature(_ ua: String) {
        #expect(EditorBrowserEngine.isWebKit(userAgent: ua))
    }

    /// Each non-WebKit token excludes a UA by itself. The real Blink UAs above
    /// all carry `Chrome/`, so they cannot show that `Chromium/`, `Edg/`,
    /// `Edge/`, `OPR/` or `Android` works alone. A mutation run (batch 14)
    /// changed each `||` between those tokens to `&&` and no test saw it.
    /// Each UA here has the Safari signature and exactly one token. The last
    /// one is the pre-KitKat Android stock browser, which names no `Chrome/`.
    @Test(arguments: [
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36",
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chromium/149.0.0.0 Safari/537.36",
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36 Edg/149.0.0.0",
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36 Edge/18.19045",
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36 Firefox/130.0",
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36 OPR/115.0.0.0",
        "Mozilla/5.0 (Linux; U; Android 4.0.3; en-us) AppleWebKit/534.30 (KHTML, like Gecko) Version/4.0 Mobile Safari/534.30",
    ])
    func eachNonWebKitTokenExcludesAUAByItself(_ ua: String) {
        #expect(!EditorBrowserEngine.isWebKit(userAgent: ua))
    }

    /// The Safari signature needs both tokens. WebKitGTK sends `AppleWebKit/`
    /// without `Safari/` and stays out of scope (the comment at the check
    /// says so). A mutation run (batch 14) changed the `&&` to `||` and no
    /// test saw it.
    @Test func appleWebKitWithoutSafariIsNotWebKit() {
        #expect(
            !EditorBrowserEngine.isWebKit(
                userAgent: "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/605.1.15 (KHTML, like Gecko)"))
    }

    @Test func absentUserAgentDefaultsToNonWebKit() {
        #expect(!EditorBrowserEngine.isWebKit(userAgent: nil))
        #expect(!EditorBrowserEngine.isWebKit(userAgent: ""))
    }
}
