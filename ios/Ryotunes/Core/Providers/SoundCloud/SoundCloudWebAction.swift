import Foundation
import UIKit
import WebKit

/// Performs SoundCloud write requests (like / unlike) from inside a hidden
/// `WKWebView` on `soundcloud.com`.
///
/// SoundCloud's write endpoints (`PUT`/`DELETE
/// /users/{me}/track_likes/{trackID}`) sit behind DataDome bot protection: a
/// plain `URLSession` request is rejected with 403 even with a valid OAuth
/// token and the right headers. Running the request as a page-context
/// `fetch(..., { credentials: 'include' })` from a real `WKWebView` (default
/// website data store, mobile Safari UA) carries the web session cookies
/// (including the `datadome` cookie set by `soundcloud.com`) and a genuine
/// browser fingerprint, so the write is accepted.
///
/// The web view is created lazily, attached to the key window's root view at
/// 1×1 (invisible, non-interactive) and reused across calls. It loads
/// `https://soundcloud.com/` once; a 15 s timeout bounds a stuck load. If the
/// web content process terminates the web view is discarded and the next call
/// reloads it.
@MainActor
final class SoundCloudWebAction: NSObject, WKNavigationDelegate {

    /// Mobile Safari UA: DataDome and SoundCloud refuse embedded-web-view UAs.
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Page whose origin (and cookies) the fetches run under.
    static let homeURL = URL(string: "https://soundcloud.com/")!

    /// Maximum time to wait for the home page to finish loading.
    static let loadTimeout: TimeInterval = 15

    private var webView: WKWebView?
    private var isLoaded = false
    private var isLoading = false
    private var currentNavigation: WKNavigation?
    private var loadWaiters: [CheckedContinuation<Bool, Never>] = []
    private var timeoutTask: Task<Void, Never>?

    // MARK: - Public API

    /// Runs an authenticated `fetch` for `url` from the `soundcloud.com` page
    /// context and returns the HTTP status code, or `nil` when the web view
    /// could not be attached/loaded or the script failed (the caller then
    /// falls back to its own transport).
    ///
    /// - Parameters:
    ///   - method: HTTP method (`"PUT"` / `"DELETE"`).
    ///   - url: Absolute api-v2 URL, including `client_id`.
    ///   - token: SoundCloud OAuth access token (sent as `OAuth <token>`).
    func fetch(method: String, url: URL, token: String) async -> Int? {
        guard await ensureLoaded() else { return nil }
        guard let webView else { return nil }
        // Run the request as a page-context fetch (carries the soundcloud.com
        // cookies and the DataDome fingerprint) and stash the outcome on
        // `window`. Plain `evaluateJavaScript` is used on purpose: the
        // `callAsyncJavaScript` Swift overlay lives in `libswiftWebKit`, which
        // is not present in every simulator runtime (the test host then fails
        // to launch with "Library not loaded: libswiftWebKit.dylib").
        let urlLiteral = Self.jsString(url.absoluteString)
        let methodLiteral = Self.jsString(method)
        let authLiteral = Self.jsString("OAuth " + token)
        let start = """
        (function () {
            window.__ryotunesWebAction = { done: false, status: null };
            try {
                fetch(\(urlLiteral), {
                    method: \(methodLiteral),
                    headers: { 'Authorization': \(authLiteral), 'Accept': 'application/json' },
                    credentials: 'include'
                }).then(function (r) {
                    window.__ryotunesWebAction = { done: true, status: r.status };
                }).catch(function () {
                    window.__ryotunesWebAction = { done: true, status: null };
                });
            } catch (e) {
                window.__ryotunesWebAction = { done: true, status: null };
            }
            return true;
        })();
        """
        guard (try? await Self.evaluate(webView, start)) != nil else { return nil }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let raw = try? await Self.evaluate(
                webView,
                "window.__ryotunesWebAction ? JSON.stringify(window.__ryotunesWebAction) : null"
            ) else { continue }
            guard let text = raw as? String,
                  let data = text.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let done = object["done"] as? Bool, done else { continue }
            if let number = object["status"] as? NSNumber {
                return number.intValue
            }
            return nil
        }
        return nil
    }

    /// A JavaScript string literal for `value` (JSON-encoded, so quotes,
    /// backslashes and newlines are escaped).
    private static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let array = String(data: data, encoding: .utf8),
              array.count >= 2 else {
            return "\"\""
        }
        return String(array.dropFirst().dropLast())
    }

    /// Evaluates JavaScript through the completion-handler API so no Swift
    /// WebKit overlay (`libswiftWebKit`) is linked.
    private static func evaluate(_ webView: WKWebView, _ script: String) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            webView.evaluateJavaScript(script) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: result)
                }
            }
        }
    }

    // MARK: - Web view lifecycle

    /// Ensures the hidden web view exists and has finished loading the
    /// SoundCloud home page. Returns false when no host window is available,
    /// the load failed, or the load timed out.
    private func ensureLoaded() async -> Bool {
        if webView != nil, isLoaded {
            return true
        }
        if webView == nil {
            guard attachWebView() else { return false }
        }
        if !isLoading {
            startLoad()
        }
        return await waitForLoad()
    }

    /// Creates the hidden web view and attaches it to the key window's root
    /// view. Uses `WKWebsiteDataStore.default()` so it shares the sign-in
    /// session cookies.
    private func attachWebView() -> Bool {
        guard let host = Self.hostView() else { return false }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 1, height: 1),
            configuration: configuration
        )
        webView.customUserAgent = Self.userAgent
        webView.navigationDelegate = self
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        host.addSubview(webView)
        self.webView = webView
        return true
    }

    /// The key window's root view (or the window itself when it has no root
    /// view controller yet), the host for the hidden web view.
    private static func hostView() -> UIView? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        return window?.rootViewController?.view ?? window
    }

    private func startLoad() {
        guard let webView else { return }
        isLoaded = false
        isLoading = true
        webView.stopLoading()
        currentNavigation = webView.load(URLRequest(url: Self.homeURL))
    }

    /// Waits for the in-flight home-page load, bounded by `loadTimeout`.
    private func waitForLoad() async -> Bool {
        if isLoaded { return true }
        if !isLoading { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            if isLoaded {
                continuation.resume(returning: true)
                return
            }
            if !isLoading {
                continuation.resume(returning: false)
                return
            }
            loadWaiters.append(continuation)
            if timeoutTask == nil {
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(Self.loadTimeout * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    self?.handleLoadTimeout()
                }
            }
        }
    }

    private func handleLoadTimeout() {
        timeoutTask = nil
        guard isLoading else { return }
        isLoading = false
        currentNavigation = nil
        webView?.stopLoading()
        finishWaiters(success: false)
    }

    private func finishWaiters(success: Bool) {
        timeoutTask?.cancel()
        timeoutTask = nil
        let waiters = loadWaiters
        loadWaiters = []
        for waiter in waiters {
            waiter.resume(returning: success)
        }
    }

    /// Tears down the hidden web view so the next `fetch` builds a fresh one.
    private func discardWebView() {
        isLoaded = false
        isLoading = false
        currentNavigation = nil
        guard let webView else { return }
        self.webView = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        if let current = currentNavigation, let navigation, navigation !== current {
            return
        }
        isLoaded = true
        isLoading = false
        currentNavigation = nil
        finishWaiters(success: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadFailure(webView: webView, navigation: navigation, error: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleLoadFailure(webView: webView, navigation: navigation, error: error)
    }

    private func handleLoadFailure(webView: WKWebView, navigation: WKNavigation?, error: Error) {
        guard webView === self.webView else { return }
        if let current = currentNavigation, let navigation, navigation !== current {
            return
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            // `stopLoading()` / a superseding load cancels the old navigation;
            // that is not a load failure. Any waiter is still bounded by the
            // timeout, and `discardWebView()` fails waiters explicitly.
            return
        }
        isLoaded = false
        isLoading = false
        currentNavigation = nil
        finishWaiters(success: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        discardWebView()
        finishWaiters(success: false)
    }
}
