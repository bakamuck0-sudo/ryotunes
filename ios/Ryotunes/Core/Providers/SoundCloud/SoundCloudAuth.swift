import Foundation
import Observation
import UIKit
import WebKit

// MARK: - Auth model

/// Persisted SoundCloud browser authorization (pass 3).
///
/// Stored as JSON (default `JSONEncoder` date encoding) under the
/// `soundcloud_auth` settings key. Mirrors Go `Auth` in
/// `internal/provider/soundcloud/auth.go` minus the desktop browser `source`.
struct SoundCloudAuth: Codable, Equatable, Sendable {
    let accessToken: String
    let clientID: String
    let expiresAt: Date
    let username: String
    let userID: String
    let subject: String?
}

extension SoundCloudAuth {
    /// A stored auth is usable while `expiresAt > now + 30 s` (the expiry
    /// margin keeps a token from dying mid-request).
    func isValid(now: Date = Date()) -> Bool {
        expiresAt > now.addingTimeInterval(SoundCloudAuthDefaults.expiryMargin)
    }
}

/// Constants shared by the auth controller, client and provider.
enum SoundCloudAuthDefaults {
    static let settingsKey = "soundcloud_auth"
    /// Safety margin before `expiresAt` (contract: 30 s).
    static let expiryMargin: TimeInterval = 30
    /// Overall sign-in timeout (contract: 5 minutes).
    static let signInTimeout: TimeInterval = 5 * 60
    /// Cookie poll interval while the sign-in sheet is up.
    static let pollInterval: TimeInterval = 1
    static let fallbackUsername = "SoundCloud"
    static let signInURL = URL(string: "https://soundcloud.com/signin")!
    static let meEndpoint = "https://api-v2.soundcloud.com/me"
}

/// Claims decoded from a SoundCloud `oauth_token` JWT payload.
struct SoundCloudTokenClaims: Equatable, Sendable {
    let expiresAt: Date
    let clientID: String?
    let subject: String?
}

// MARK: - Auth controller

/// Owns the SoundCloud sign-in state (`soundcloud_auth` settings key) and runs
/// the `WKWebView` cookie sign-in flow.
///
/// `signIn()` presents SoundCloud's sign-in page in a sheet backed by
/// `WKWebsiteDataStore.default()`, polls its cookie store for the
/// `oauth_token` cookie, decodes the JWT payload (`exp`, `client_id`/`azp`,
/// `sub`), proves the token with `GET /me?client_id=…` +
/// `Authorization: OAuth <token>`, adopts the result and dismisses the sheet.
/// Cancelling throws `CancellationError`; the 5 minute timeout throws
/// `ProviderError.offline`.
@MainActor
@Observable
final class SoundCloudAuthController {

    /// Settings key holding the JSON-encoded `SoundCloudAuth`.
    nonisolated static var settingsKey: String { SoundCloudAuthDefaults.settingsKey }
    /// Expiry safety margin in seconds.
    nonisolated static var expiryMargin: TimeInterval { SoundCloudAuthDefaults.expiryMargin }

    private(set) var auth: SoundCloudAuth?

    var isSignedIn: Bool { auth != nil }
    var username: String? { auth?.username }

    private let settings: SettingsStore
    private let session: URLSession

    /// Background `soundcloud.com` cookie deletion started by `signOut()` or
    /// `handleRejected()`; `signIn()` awaits it before presenting the sheet.
    @ObservationIgnored private var cookieClearingTask: Task<Void, Never>?

    /// Loads the persisted `soundcloud_auth` blob, if any.
    /// - Parameters:
    ///   - settings: Settings store used to read/write `soundcloud_auth`.
    ///   - session: Session used to prove the token against `GET /me`
    ///     (injectable for tests; defaults to `URLSession.shared`).
    init(settings: SettingsStore, session: URLSession = .shared) {
        self.settings = settings
        self.session = session
        self.auth = Self.loadAuth(from: settings)
    }

    // MARK: - State

    /// The stored auth when it is still usable (more than 30 s before expiry).
    func validAuth() -> SoundCloudAuth? {
        guard let current = self.auth, current.isValid() else { return nil }
        return current
    }

    /// Test seam: installs `auth` as the current session and persists it.
    func adopt(_ auth: SoundCloudAuth) {
        self.auth = auth
        persist(auth)
    }

    /// Clears the stored authorization and removes `soundcloud.com` cookies
    /// from the default website data store. State and the settings key are
    /// cleared synchronously; cookie deletion runs in the background and the
    /// next `signIn()` awaits it before presenting the sheet.
    func signOut() {
        clearState()
        scheduleCookieClear()
    }

    /// SoundCloud refused the stored token (401/403 on a personal request):
    /// drop it so the UI flips back to signed out, and clear the browser
    /// cookies so a stale `oauth_token` cannot trap the next sign-in.
    func handleRejected() {
        DiagLog.shared.warn(source: "auth", target: "soundcloud", "Session rejected; signed out")
        clearState()
        scheduleCookieClear()
    }

    /// Starts deleting `soundcloud.com` cookies, chained after any clear
    /// already in flight, and stores the task for the next `signIn()`.
    private func scheduleCookieClear() {
        let previous = cookieClearingTask
        cookieClearingTask = Task {
            if let previous { await previous.value }
            await Self.clearSoundCloudCookies()
        }
    }

    private func clearState() {
        self.auth = nil
        try? settings.set(nil, for: SoundCloudAuthDefaults.settingsKey)
    }

    private func persist(_ auth: SoundCloudAuth) {
        guard let data = try? JSONEncoder().encode(auth),
              let raw = String(data: data, encoding: .utf8) else {
            return
        }
        try? settings.set(raw, for: SoundCloudAuthDefaults.settingsKey)
    }

    nonisolated static func loadAuth(from settings: SettingsStore) -> SoundCloudAuth? {
        guard let raw = settings.string(SoundCloudAuthDefaults.settingsKey),
              let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(SoundCloudAuth.self, from: data)
    }

    // MARK: - JWT decoding (pure, unit-tested)

    /// Builds a candidate `SoundCloudAuth` from an `oauth_token` JWT.
    ///
    /// Decodes the middle base64url segment (padded as needed) and reads
    /// `exp` (seconds since 1970), `client_id`/`azp` and `sub`. Returns `nil`
    /// for malformed tokens, missing `exp`, or tokens that expire within the
    /// 30 s expiry margin at `now` (so a nearly-expired cookie is ignored and
    /// polling continues for a fresh one). The username is left empty and the
    /// user id falls back to `sub`; `signIn()` fills both from `GET /me`.
    nonisolated static func auth(
        fromOAuthToken token: String,
        clientID: String,
        now: Date = Date()
    ) -> SoundCloudAuth? {
        guard let claims = decodeTokenClaims(token) else { return nil }
        guard claims.expiresAt > now.addingTimeInterval(SoundCloudAuthDefaults.expiryMargin) else {
            return nil
        }
        // Mirror Go `subjectUserID`: only a numeric `sub` is a user id.
        let numericSubject = claims.subject.flatMap { subject -> String? in
            guard !subject.isEmpty,
                  subject.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
                return nil
            }
            return subject
        }
        return SoundCloudAuth(
            accessToken: token,
            clientID: claims.clientID ?? clientID,
            expiresAt: claims.expiresAt,
            username: "",
            userID: numericSubject ?? "",
            subject: claims.subject
        )
    }

    nonisolated static func decodeTokenClaims(_ token: String) -> SoundCloudTokenClaims? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        guard let payload = base64URLDecode(String(parts[1])) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: payload, options: []),
              let dictionary = object as? [String: Any] else {
            return nil
        }
        guard let exp = numericValue(dictionary["exp"]), exp.isFinite, exp > 0 else {
            return nil
        }
        let resolvedClientID = nonEmptyString(dictionary["client_id"])
            ?? nonEmptyString(dictionary["azp"])
        let subject = nonEmptyString(dictionary["sub"])
        return SoundCloudTokenClaims(
            expiresAt: Date(timeIntervalSince1970: exp),
            clientID: resolvedClientID,
            subject: subject
        )
    }

    /// Base64url decode accepting unpadded or padded input.
    nonisolated static func base64URLDecode(_ raw: String) -> Data? {
        guard !raw.isEmpty else { return nil }
        var value = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = value.count % 4
        if remainder > 0 {
            value += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: value)
    }

    nonisolated private static func numericValue(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber {
            return number.doubleValue
        }
        if let string = raw as? String {
            return Double(string)
        }
        return nil
    }

    nonisolated private static func nonEmptyString(_ raw: Any?) -> String? {
        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = raw as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    // MARK: - Sign-in

    /// Presents SoundCloud's sign-in page and adopts the resulting token.
    ///
    /// - Throws: `CancellationError` when the user cancels or dismisses the
    ///   sheet; `ProviderError.offline` when no sign-in completes within
    ///   5 minutes or the proving request cannot reach SoundCloud; other
    ///   `ProviderError`s mapped from the `GET /me` response.
    func signIn() async throws {
        // A stale `oauth_token` cookie from an earlier session must never be
        // presented to the sign-in page: await any pending sign-out cleanup
        // and clear `soundcloud.com` cookies before showing the sheet.
        let pendingClear = cookieClearingTask
        cookieClearingTask = nil
        if let pendingClear { await pendingClear.value }
        await Self.clearSoundCloudCookies()

        guard let presenter = Self.topViewController(), presenter.view.window != nil else {
            throw ProviderError.unavailable
        }
        let sheet = SoundCloudSignInSheet()
        sheet.present(from: presenter)
        defer { sheet.close() }

        let deadline = Date().addingTimeInterval(SoundCloudAuthDefaults.signInTimeout)
        let pollNanoseconds = UInt64(SoundCloudAuthDefaults.pollInterval * 1_000_000_000)
        var rejectedTokens = Set<String>()

        while true {
            try Task.checkCancellation()
            if sheet.isCancelled || sheet.isDismissed {
                throw CancellationError()
            }

            if let token = await sheet.currentOAuthToken(),
               !rejectedTokens.contains(token),
               let candidate = Self.auth(fromOAuthToken: token, clientID: SoundCloudClientID.fallbackClientID) {
                let outcome = try await prove(token: token, clientID: candidate.clientID)
                switch outcome {
                case .success(let user):
                    if sheet.isCancelled || sheet.isDismissed {
                        throw CancellationError()
                    }
                    let trimmedName = user.username.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = SoundCloudAuth(
                        accessToken: token,
                        clientID: candidate.clientID,
                        expiresAt: candidate.expiresAt,
                        username: trimmedName.isEmpty ? SoundCloudAuthDefaults.fallbackUsername : user.username,
                        userID: user.id > 0 ? String(user.id) : candidate.userID,
                        subject: candidate.subject
                    )
                    sheet.close()
                    adopt(resolved)
                    return
                case .rejected:
                    // A stale cookie from an earlier session: remember the
                    // refused token, delete the SoundCloud cookies so the
                    // same value cannot be picked again, and reload the
                    // sign-in page so the login form is actually shown.
                    rejectedTokens.insert(token)
                    await Self.clearSoundCloudCookies()
                    sheet.reloadSignInPage()
                }
            }

            if Date() >= deadline {
                throw ProviderError.offline
            }
            await sheet.waitForWakeOrTimeout(pollNanoseconds)
        }
    }

    private enum ProveOutcome {
        case success(SCUser)
        case rejected
    }

    /// `GET https://api-v2.soundcloud.com/me?client_id=<clientID>` with
    /// `Authorization: OAuth <token>`.
    private func prove(token: String, clientID: String) async throws -> ProveOutcome {
        let encoded = SoundCloudClient.percentEncodeQuery(clientID)
        guard let url = URL(string: SoundCloudAuthDefaults.meEndpoint + "?client_id=" + encoded) else {
            throw ProviderError.decoding("Invalid SoundCloud /me URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("OAuth " + token, forHTTPHeaderField: "Authorization")
        request.setValue(SoundCloudClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw ProviderError.offline
        }
        let data = result.0
        let response = result.1

        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.offline
        }
        switch http.statusCode {
        case 200..<300:
            do {
                return .success(try JSONDecoder().decode(SCUser.self, from: data))
            } catch {
                throw ProviderError.decoding(String(describing: error))
            }
        case 401, 403:
            return .rejected
        case 404:
            throw ProviderError.notFound
        case 500..<600:
            throw ProviderError.offline
        default:
            throw ProviderError.http(http.statusCode)
        }
    }

    // MARK: - Cookies and presentation (MainActor)

    /// Top-most view controller of the key window (walking
    /// `presentedViewController`).
    static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        guard var top = window?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    /// Every cookie in the default (persistent) website data store, shared
    /// with the sign-in `WKWebView`.
    static func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    nonisolated static func isSoundCloudCookieDomain(_ domain: String) -> Bool {
        domain.lowercased().contains("soundcloud.com")
    }

    /// The non-empty `oauth_token` cookie for `soundcloud.com` with the latest
    /// `expiresDate`. `getAllCookies` order is unspecified, so the expiry is
    /// compared explicitly; a session cookie (no `expiresDate`) never shadows
    /// a dated cookie but is still adopted when it is the only candidate.
    nonisolated static func oauthToken(from cookies: [HTTPCookie]) -> String? {
        var best: (value: String, expires: Date)?
        for cookie in cookies where cookie.name == "oauth_token" {
            guard isSoundCloudCookieDomain(cookie.domain) else { continue }
            let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let expires = cookie.expiresDate ?? .distantPast
            if let current = best {
                if expires > current.expires {
                    best = (cookie.value, expires)
                }
            } else {
                best = (cookie.value, expires)
            }
        }
        return best?.value
    }

    /// Deletes every `soundcloud.com` cookie from the default (persistent)
    /// website data store shared with the sign-in `WKWebView`.
    static func clearSoundCloudCookies() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await allCookies()
        for cookie in cookies where isSoundCloudCookieDomain(cookie.domain) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.delete(cookie, completionHandler: { continuation.resume() })
            }
        }
    }
}

// MARK: - Sign-in sheet

/// Owns the presented `UIViewController` + `WKWebView` while `signIn()` waits.
/// Strongly held by the awaiting `signIn()` call; the web view's navigation
/// delegate and the presentation controller's delegate are weak, so the sheet
/// must stay alive for the duration of the presentation.
@MainActor
private final class SoundCloudSignInSheet: NSObject, WKNavigationDelegate, WKUIDelegate, UIAdaptivePresentationControllerDelegate {

    private(set) var isCancelled = false
    private(set) var isDismissed = false

    private var isClosed = false
    private var wakePending = false
    private var waitContinuation: CheckedContinuation<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var presentedController: UIViewController?
    private var webView: WKWebView?
    private var popupController: UIViewController?
    private var popupWebView: WKWebView?

    /// Full mobile Safari UA: social sign-in providers (notably Google) refuse
    /// embedded web views whose UA lacks the Safari token.
    private static let safariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    func present(from presenter: UIViewController) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.default()
        // Social sign-in (Google, Apple, Facebook) opens a popup via
        // window.open; allow it to reach the UI delegate below.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.customUserAgent = Self.safariUserAgent
        webView.translatesAutoresizingMaskIntoConstraints = false
        self.webView = webView

        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        controller.modalPresentationStyle = .pageSheet

        let cancelButton = UIButton(type: .system)
        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        let titleLabel = UILabel()
        titleLabel.text = "SoundCloud"
        titleLabel.font = UIFont.preferredFont(forTextStyle: .headline)
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(cancelButton)
        header.addSubview(titleLabel)
        controller.view.addSubview(header)
        controller.view.addSubview(webView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),
            cancelButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            cancelButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            webView.topAnchor.constraint(equalTo: header.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor)
        ])

        presentedController = controller
        presenter.present(controller, animated: true)
        // Set after `present` so the presentation controller definitely exists
        // (swipe-to-dismiss is treated as a cancel).
        controller.presentationController?.delegate = self
        webView.load(URLRequest(url: SoundCloudAuthDefaults.signInURL))
    }

    @objc private func cancelTapped() {
        cancel()
    }

    func cancel() {
        guard !isCancelled, !isDismissed else { return }
        isCancelled = true
        wake()
    }

    func currentOAuthToken() async -> String? {
        let cookies = await SoundCloudAuthController.allCookies()
        return SoundCloudAuthController.oauthToken(from: cookies)
    }

    /// Reloads the sign-in page after a rejected cookie was deleted, so the
    /// login form is shown instead of the stale authenticated session.
    func reloadSignInPage() {
        guard !isClosed else { return }
        webView?.load(URLRequest(url: SoundCloudAuthDefaults.signInURL))
    }

    /// Dismisses the sheet and wakes any waiter. Idempotent.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        sleepTask?.cancel()
        sleepTask = nil
        dismissPopup()
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        if let controller = presentedController, controller.presentingViewController != nil {
            controller.dismiss(animated: true)
        }
        presentedController = nil
        webView = nil
        if let continuation = waitContinuation {
            waitContinuation = nil
            continuation.resume()
        }
    }

    /// Waits until the poll interval elapses, a navigation finishes, the user
    /// cancels/dismisses, or the sheet closes.
    func waitForWakeOrTimeout(_ nanoseconds: UInt64) async {
        if isCancelled || isDismissed || isClosed {
            return
        }
        if wakePending {
            wakePending = false
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if wakePending || isCancelled || isDismissed || isClosed {
                wakePending = false
                continuation.resume()
                return
            }
            waitContinuation = continuation
            sleepTask = Task { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: nanoseconds)
                } catch {
                    return
                }
                self?.wake()
            }
        }
    }

    private func wake() {
        sleepTask?.cancel()
        sleepTask = nil
        if let continuation = waitContinuation {
            waitContinuation = nil
            continuation.resume()
        } else {
            wakePending = true
        }
    }

    // MARK: WKUIDelegate

    /// SoundCloud's "Continue with Google / Apple / Facebook" buttons call
    /// `window.open` (a popup). WKWebView asks its UI delegate for the new web
    /// view; return a child WKWebView (built with the supplied configuration)
    /// shown in its own sheet so the popup keeps its `window.opener` link to
    /// the sign-in page and can close itself when the OAuth flow finishes.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard !isClosed, !isCancelled, !isDismissed else { return nil }
        let host = popupController ?? presentedController
        guard let host, host.presentingViewController != nil || host.presentedViewController != nil else {
            return nil
        }
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.uiDelegate = self
        child.navigationDelegate = self
        child.customUserAgent = Self.safariUserAgent
        child.translatesAutoresizingMaskIntoConstraints = false

        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        controller.modalPresentationStyle = .pageSheet

        let closeButton = UIButton(type: .system)
        closeButton.setTitle("Close", for: .normal)
        closeButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(popupCloseTapped), for: .touchUpInside)

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(closeButton)
        controller.view.addSubview(header)
        controller.view.addSubview(child)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),
            closeButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            closeButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            child.topAnchor.constraint(equalTo: header.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            child.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor)
        ])

        popupWebView = child
        popupController = controller
        host.present(controller, animated: true)
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard webView === popupWebView else { return }
        dismissPopup()
    }

    @objc private func popupCloseTapped() {
        dismissPopup()
    }

    private func dismissPopup() {
        guard popupWebView != nil || popupController != nil else { return }
        popupWebView?.uiDelegate = nil
        popupWebView?.navigationDelegate = nil
        popupWebView?.stopLoading()
        popupWebView = nil
        if let controller = popupController {
            if controller.presentingViewController != nil {
                controller.dismiss(animated: true)
            }
        }
        popupController = nil
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Poll the cookie store as soon as a page finishes loading instead of
        // waiting for the next 1 s tick.
        wake()
    }

    // MARK: UIAdaptivePresentationControllerDelegate

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        isDismissed = true
        wake()
    }
}
