import CryptoKit
import Foundation
import Observation
import UIKit
import WebKit

// MARK: - Auth model

/// Persisted YouTube Music browser session (pass 5).
///
/// Stored as JSON (default `JSONEncoder` date encoding) under the `youtube_auth`
/// settings key. `cookies` is the snapshot of the `youtube.com` / `google.com`
/// cookies captured from the `WKWebView` sign-in sheet; `sapisid` and
/// `cookieHeader()` derive the headers used for authenticated InnerTube
/// requests (mirroring Go `internal/provider/youtube/transport.go`:
/// `SAPISIDHash`, `sapisidCookie`, `youtubeCookieHeader`).
struct YouTubeAuth: Codable, Equatable, Sendable {
    struct Cookie: Codable, Equatable, Sendable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expiresAt: Date?
        let secure: Bool
    }

    let cookies: [Cookie]
    /// `activeAccountHeaderRenderer.accountName` (falls back to
    /// `channelHandle` when the account menu gave no name).
    let accountName: String?
    let email: String?
    /// `activeAccountHeaderRenderer.browseId` (`UC…` channel id).
    let channelID: String?
    let updatedAt: Date

    init(
        cookies: [Cookie],
        accountName: String? = nil,
        email: String? = nil,
        channelID: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.cookies = cookies
        self.accountName = accountName
        self.email = email
        self.channelID = channelID
        self.updatedAt = updatedAt
    }
}

/// Account details read from an `account/account_menu` response.
struct YouTubeAccountMenu: Equatable, Sendable {
    let accountName: String?
    let email: String?
    let channelHandle: String?
    /// `activeAccountHeaderRenderer.browseId` when it is a `UC…` channel id.
    let channelID: String?

    init(
        accountName: String? = nil,
        email: String? = nil,
        channelHandle: String? = nil,
        channelID: String? = nil
    ) {
        self.accountName = accountName
        self.email = email
        self.channelHandle = channelHandle
        self.channelID = channelID
    }
}

/// Constants shared by the auth controller, client and provider.
enum YouTubeAuthDefaults {
    /// Settings key holding the JSON-encoded `YouTubeAuth`.
    static let settingsKey = "youtube_auth"
    /// Overall sign-in timeout (contract: 5 minutes).
    static let signInTimeout: TimeInterval = 5 * 60
    /// Cookie poll interval while the sign-in sheet is up.
    static let pollInterval: TimeInterval = 1
    /// Google's sign-in page for YouTube, continuing through YouTube's own
    /// sign-in handshake (`www.youtube.com/signin?...&next=music.youtube.com`)
    /// so Google also sets the `.youtube.com` cookies (`SAPISID`,
    /// `__Secure-3PAPISID`, `LOGIN_INFO`) the InnerTube session needs. Loading
    /// `music.youtube.com` directly (or continuing straight to it) just opens
    /// the guest web app without those cookies.
    static let signInURL = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&uilel=3&passive=true&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop%26hl%3Den%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F&hl=en")!
    /// Origin bound into the SAPISIDHASH digest (Go `musicOrigin`).
    static let sapisidOrigin = "https://music.youtube.com"
    /// Signed-in account menu endpoint (relative to the InnerTube base).
    static let accountMenuEndpoint = "account/account_menu"
}

// MARK: - Cookie helpers (pure, unit-tested)

extension YouTubeAuth {

    /// The value of the `SAPISID` cookie, else `__Secure-3PAPISID`, among the
    /// non-expired cookies that apply to YouTube.
    var sapisid: String? {
        Self.sapisidValue(from: cookies, now: Date())
    }

    /// `SAPISID` or `__Secure-3PAPISID` from the cookies that apply to
    /// `music.youtube.com` (non-expired, `youtube.com` domain, most-specific
    /// host wins). Mirrors Go `sapisidCookie` over the filtered header.
    static func sapisidValue(from cookies: [Cookie], now: Date = Date()) -> String? {
        let selected = selectedCookies(from: cookies, now: now)
        if let value = selected["SAPISID"]?.value, !value.isEmpty { return value }
        if let value = selected["__Secure-3PAPISID"]?.value, !value.isEmpty { return value }
        return nil
    }

    /// `Cookie` header for a request to `music.youtube.com`: the non-expired
    /// cookies that apply to `music.youtube.com` (google.com cookies and
    /// `www.youtube.com` / `m.youtube.com` cookies are kept in the snapshot
    /// for completeness but never sent to the Music host), duplicate names
    /// resolved in favour of the most-specific host (longer path breaks ties,
    /// like Go `youtubeCookieHeader`), sorted by name.
    func cookieHeader(now: Date = Date()) -> String {
        Self.cookieHeader(from: cookies, now: now)
    }

    static func cookieHeader(from cookies: [Cookie], now: Date = Date()) -> String {
        let selected = selectedCookies(from: cookies, now: now)
        return selected.keys.sorted()
            .compactMap { name in selected[name].map { "\(name)=\($0.value)" } }
            .joined(separator: "; ")
    }

    /// `SAPISIDHASH <epoch>_<sha1hex>` where the digest is the lowercase hex
    /// SHA-1 of `"<epoch> <sapisid> <origin>"` (mirrors Go `SAPISIDHash`;
    /// `origin` is `https://music.youtube.com`).
    static func sapisidHash(
        sapisid: String,
        origin: String = YouTubeAuthDefaults.sapisidOrigin,
        now: Date = Date()
    ) -> String {
        let epoch = Int(now.timeIntervalSince1970)
        let input = "\(epoch) \(sapisid) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", Int($0)) }.joined()
        return "SAPISIDHASH \(epoch)_\(hex)"
    }

    /// True for cookie domains that apply to YouTube (`youtube.com` or any
    /// subdomain, with or without the leading dot).
    static func isYouTubeCookieDomain(_ domain: String) -> Bool {
        let host = normalizedHost(domain)
        return host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    /// True for cookie domains that apply to Google (`google.com` or any
    /// subdomain, with or without the leading dot).
    static func isGoogleCookieDomain(_ domain: String) -> Bool {
        let host = normalizedHost(domain)
        return host == "google.com" || host.hasSuffix(".google.com")
    }

    /// Whether `cookie` is expired at `now` (session cookies never expire).
    static func isExpired(_ cookie: Cookie, now: Date) -> Bool {
        guard let expiresAt = cookie.expiresAt else { return false }
        return expiresAt <= now
    }

    /// True for cookie domains that apply to `music.youtube.com`: the
    /// registrable `youtube.com` domain and the `music.youtube.com` host
    /// (with or without the leading dot). A cookie scoped to
    /// `www.youtube.com` or `m.youtube.com` is never sent to the Music host
    /// and must not shadow a `.youtube.com` cookie.
    static func appliesToMusicYouTube(_ domain: String) -> Bool {
        let host = normalizedHost(domain)
        return host == "youtube.com" || host == "music.youtube.com"
    }

    /// Host specificity used to pick between same-named cookies: the length
    /// of the host without its leading dot (Go `youtubeCookieHeader`).
    static func hostSpecificity(_ domain: String) -> Int {
        normalizedHost(domain).count
    }

    /// Non-expired cookies that apply to `music.youtube.com`, deduplicated by
    /// name with the most-specific host (then longest path) winning.
    private static func selectedCookies(from cookies: [Cookie], now: Date) -> [String: Cookie] {
        var selected: [String: Cookie] = [:]
        for cookie in cookies {
            guard !cookie.name.isEmpty,
                  appliesToMusicYouTube(cookie.domain),
                  !isExpired(cookie, now: now) else {
                continue
            }
            if let existing = selected[cookie.name] {
                let candidateSpecificity = hostSpecificity(cookie.domain)
                let existingSpecificity = hostSpecificity(existing.domain)
                if candidateSpecificity < existingSpecificity { continue }
                if candidateSpecificity == existingSpecificity && cookie.path.count <= existing.path.count {
                    continue
                }
            }
            selected[cookie.name] = cookie
        }
        return selected
    }

    private static func normalizedHost(_ domain: String) -> String {
        var host = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while host.hasPrefix(".") { host.removeFirst() }
        return host
    }

    // MARK: - Building auth from WKWebView cookies

    /// Snapshots the `youtube.com` / `google.com` cookies from the sign-in
    /// `WKWebView` into a `YouTubeAuth`, filling the account fields from the
    /// `account/account_menu` answer when one was fetched.
    static func auth(
        from cookies: [HTTPCookie],
        account: YouTubeAccountMenu? = nil,
        now: Date = Date()
    ) -> YouTubeAuth {
        let snapshot = cookies.compactMap { cookie -> Cookie? in
            let domain = cookie.domain
            guard isYouTubeCookieDomain(domain) || isGoogleCookieDomain(domain) else { return nil }
            guard !cookie.name.isEmpty, !cookie.value.isEmpty else { return nil }
            return Cookie(
                name: cookie.name,
                value: cookie.value,
                domain: domain,
                path: cookie.path.isEmpty ? "/" : cookie.path,
                expiresAt: cookie.expiresDate,
                secure: cookie.isSecure
            )
        }.sorted { lhs, rhs in
            if lhs.domain != rhs.domain { return lhs.domain < rhs.domain }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.path < rhs.path
        }

        let name = nonEmpty(account?.accountName) ?? nonEmpty(account?.channelHandle)
        return YouTubeAuth(
            cookies: snapshot,
            accountName: name,
            email: nonEmpty(account?.email),
            channelID: nonEmpty(account?.channelID),
            updatedAt: now
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Outcome of proving a candidate cookie session against
/// `account/account_menu` during sign-in.
enum AccountMenuOutcome: Equatable {
    case success(YouTubeAccountMenu)
    /// 401: the cookie itself was refused; clear cookies and reload the
    /// sign-in page.
    case rejected
    /// 403: YouTube refused the request (bot/network gate), not the cookie;
    /// keep the cookies, stop polling and report `.http(403)`.
    case blocked
    /// Unreachable or unreadable: adopt the session without account details.
    case unavailable
}

/// Classification of the HTTP status of the `account/account_menu` proof.
enum AccountMenuStatusClass: Equatable {
    case ok
    case rejected
    case blocked
    case unavailable
}

// MARK: - Auth controller

/// Owns the YouTube Music sign-in state (`youtube_auth` settings key) and runs
/// the `WKWebView` cookie sign-in flow.
///
/// `signIn()` clears stale YouTube/Google cookies, presents
/// `https://music.youtube.com/` in a sheet backed by
/// `WKWebsiteDataStore.default()`, polls its cookie store for `SAPISID` /
/// `__Secure-3PAPISID` on `youtube.com`, proves the session with
/// `account/account_menu` (Cookie + `Authorization: SAPISIDHASH …`), adopts
/// the snapshot and dismisses the sheet. A 401 from the proof clears the
/// cookies and reloads the sign-in page; a 403 (bot/network gate) keeps the
/// cookies, dismisses the sheet and throws `ProviderError.http(403)`.
/// Cancelling throws `CancellationError`; the 5 minute timeout throws
/// `ProviderError.offline`.
///
/// Mirrors the `SoundCloudAuthController` pattern (and the browser-handoff part
/// of Go `internal/provider/youtube/auth.go`).
@MainActor
@Observable
final class YouTubeAuthController {

    /// Settings key holding the JSON-encoded `YouTubeAuth`.
    nonisolated static var settingsKey: String { YouTubeAuthDefaults.settingsKey }

    private(set) var auth: YouTubeAuth?

    var isSignedIn: Bool { auth != nil }
    var displayName: String? { auth?.accountName ?? auth?.email }

    private let settings: SettingsStore
    private let session: URLSession

    /// Background cookie deletion started by `signOut()`; `signIn()` awaits it
    /// before presenting the sheet.
    @ObservationIgnored private var cookieClearingTask: Task<Void, Never>?

    /// Loads the persisted `youtube_auth` blob, if any.
    /// - Parameters:
    ///   - settings: Settings store used to read/write `youtube_auth`.
    ///   - session: Session used for the `account/account_menu` proof
    ///     (injectable for tests; defaults to `URLSession.shared`).
    init(settings: SettingsStore, session: URLSession = .shared) {
        self.settings = settings
        self.session = session
        self.auth = Self.loadAuth(from: settings)
    }

    // MARK: - State

    /// The stored auth (cookies carry their own expiry; the client filters
    /// expired cookies when building headers).
    func currentAuth() -> YouTubeAuth? {
        auth
    }

    /// Test seam: installs `auth` as the current session and persists it.
    func adopt(_ auth: YouTubeAuth) {
        persist(auth)
    }

    /// Installs `auth` as the current session and writes it through to
    /// `youtube_auth`.
    func persist(_ auth: YouTubeAuth) {
        self.auth = auth
        guard let data = try? JSONEncoder().encode(auth),
              let raw = String(data: data, encoding: .utf8) else {
            return
        }
        try? settings.set(raw, for: YouTubeAuthDefaults.settingsKey)
    }

    /// Clears the stored session and removes the YouTube/Google cookies from
    /// the default website data store. State and the settings key are cleared
    /// synchronously; cookie deletion runs in the background and the next
    /// `signIn()` awaits it before presenting the sheet.
    func signOut() {
        clearState()
        scheduleCookieClear()
    }

    /// YouTube refused the stored session (401 on an authenticated request):
    /// drop it so the UI flips back to signed out. Cookies are cleared by the
    /// next `signIn()` before presenting the sheet.
    func handleRejected() {
        DiagLog.shared.warn(source: "auth", target: "youtube", "Session rejected; signed out")
        clearState()
    }

    /// Starts deleting YouTube/Google cookies, chained after any clear already
    /// in flight, and stores the task for the next `signIn()`.
    private func scheduleCookieClear() {
        let previous = cookieClearingTask
        cookieClearingTask = Task {
            if let previous { await previous.value }
            await Self.clearYouTubeCookies()
        }
    }

    private func clearState() {
        self.auth = nil
        try? settings.set(nil, for: YouTubeAuthDefaults.settingsKey)
    }

    nonisolated static func loadAuth(from settings: SettingsStore) -> YouTubeAuth? {
        guard let raw = settings.string(YouTubeAuthDefaults.settingsKey),
              let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(YouTubeAuth.self, from: data)
    }

    // MARK: - Sign-in

    /// Presents YouTube Music's page and adopts the resulting cookie session.
    ///
    /// - Throws: `CancellationError` when the user cancels or dismisses the
    ///   sheet; `ProviderError.offline` when no sign-in completes within
    ///   5 minutes; `ProviderError.http(403)` when the account-menu proof is
    ///   blocked (cookies are kept); `ProviderError.unavailable` when there is
    ///   no presenter.
    func signIn() async throws {
        // A stale cookie from an earlier session must never be presented to
        // the sign-in page: await any pending sign-out cleanup and clear
        // YouTube/Google cookies before showing the sheet.
        let pendingClear = cookieClearingTask
        cookieClearingTask = nil
        if let pendingClear { await pendingClear.value }
        await Self.clearYouTubeCookies()

        guard let presenter = Self.topViewController(), presenter.view.window != nil else {
            throw ProviderError.unavailable
        }
        let sheet = YouTubeSignInSheet()
        sheet.present(from: presenter)
        defer { sheet.close() }

        let deadline = Date().addingTimeInterval(YouTubeAuthDefaults.signInTimeout)
        let pollNanoseconds = UInt64(YouTubeAuthDefaults.pollInterval * 1_000_000_000)
        // Sessions YouTube refused stay refused for the rest of this sign-in,
        // so the loop cannot spin on a stale cookie.
        var rejectedSapisids = Set<String>()

        while true {
            try Task.checkCancellation()
            if sheet.isCancelled || sheet.isDismissed {
                throw CancellationError()
            }

            let cookies = await Self.allCookies()
            if let candidate = Self.sapisidCookie(from: cookies) {
                let sapisid = candidate.value
                if !rejectedSapisids.contains(sapisid) {
                    let pending = YouTubeAuth.auth(from: cookies, account: nil, now: Date())
                    let outcome = try await fetchAccountMenu(auth: pending)
                    switch outcome {
                    case .success(let menu):
                        if sheet.isCancelled || sheet.isDismissed {
                            throw CancellationError()
                        }
                        let latest = await Self.allCookies()
                        let snapshot = Self.sapisidCookie(from: latest) != nil ? latest : cookies
                        let resolved = YouTubeAuth.auth(from: snapshot, account: menu, now: Date())
                        sheet.close()
                        adopt(resolved)
                        return
                    case .rejected:
                        // A stale cookie from an earlier session: remember the
                        // refused SAPISID, delete the YouTube/Google cookies so
                        // the same value cannot be picked again, and reload the
                        // page so the sign-in form is actually shown.
                        rejectedSapisids.insert(sapisid)
                        await Self.clearYouTubeCookies()
                        sheet.reloadSignInPage()
                    case .blocked:
                        // 403 is YouTube's bot/network gate, not a bad cookie:
                        // keep the cookies, dismiss the sheet and stop polling
                        // so the user can retry later on another network.
                        sheet.close()
                        throw ProviderError.http(403)
                    case .unavailable:
                        // The account menu was unreachable or unreadable: adopt
                        // the session with no account details.
                        if sheet.isCancelled || sheet.isDismissed {
                            throw CancellationError()
                        }
                        let latest = await Self.allCookies()
                        let snapshot = Self.sapisidCookie(from: latest) != nil ? latest : cookies
                        let resolved = YouTubeAuth.auth(from: snapshot, account: nil, now: Date())
                        sheet.close()
                        adopt(resolved)
                        return
                    }
                }
            }

            if Date() >= deadline {
                throw ProviderError.offline
            }
            await sheet.waitForWakeOrTimeout(pollNanoseconds)
        }
    }

    /// Classifies the HTTP status of the `account/account_menu` proof:
    /// 2xx → `.ok`; 401 → `.rejected` (stale cookie: clear + reload);
    /// 403 → `.blocked` (bot/network gate: keep cookies, abort with
    /// `.http(403)`); anything else → `.unavailable` (adopt without account
    /// details).
    nonisolated static func classifyAccountMenuStatus(_ statusCode: Int) -> AccountMenuStatusClass {
        switch statusCode {
        case 200..<300: return .ok
        case 401: return .rejected
        case 403: return .blocked
        default: return .unavailable
        }
    }

    /// `POST account/account_menu` with the candidate session's cookies and
    /// SAPISIDHASH headers. 401 → `.rejected`; 403 → `.blocked`; any other
    /// failure is reported as `.unavailable` so sign-in can still adopt the
    /// cookies without account details.
    func fetchAccountMenu(auth: YouTubeAuth) async throws -> AccountMenuOutcome {
        let base = YouTubeClient.defaultAPIBase.absoluteString
        guard let url = URL(string: base + YouTubeAuthDefaults.accountMenuEndpoint + "?prettyPrint=false") else {
            return .unavailable
        }
        let stamp = Date()
        let visitor = settings.string(YouTubeClient.settingsKey)
        let payload: [String: Any] = ["context": YTClientConfig.webRemix.context(visitorData: visitor)]
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return .unavailable
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpBody = body
        YouTubeClient.applyHeaders(
            to: &request,
            client: .webRemix,
            visitorData: visitor,
            auth: auth,
            now: stamp
        )

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return .unavailable
        }
        let data = result.0
        guard let http = result.1 as? HTTPURLResponse else { return .unavailable }
        switch Self.classifyAccountMenuStatus(http.statusCode) {
        case .ok:
            guard let object = try? JSONSerialization.jsonObject(with: data, options: []),
                  let root = object as? [String: Any] else {
                return .unavailable
            }
            return .success(YouTubeParser.accountMenu(from: root))
        case .rejected:
            return .rejected
        case .blocked:
            return .blocked
        case .unavailable:
            return .unavailable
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

    nonisolated static func isYouTubeCookieDomain(_ domain: String) -> Bool {
        YouTubeAuth.isYouTubeCookieDomain(domain)
    }

    nonisolated static func isGoogleCookieDomain(_ domain: String) -> Bool {
        YouTubeAuth.isGoogleCookieDomain(domain)
    }

    /// The non-empty, non-expired `SAPISID` (preferred) or
    /// `__Secure-3PAPISID` cookie on a `youtube.com` domain. `getAllCookies`
    /// order is unspecified, so candidates are compared explicitly: `SAPISID`
    /// beats `__Secure-3PAPISID`, then the latest expiry wins; a session
    /// cookie never shadows a dated cookie but is still adopted when it is the
    /// only candidate.
    nonisolated static func sapisidCookie(from cookies: [HTTPCookie], now: Date = Date()) -> HTTPCookie? {
        var best: (cookie: HTTPCookie, rank: Int, expires: Date)?
        for cookie in cookies where cookie.name == "SAPISID" || cookie.name == "__Secure-3PAPISID" {
            guard isYouTubeCookieDomain(cookie.domain) else { continue }
            guard !cookie.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let expires = cookie.expiresDate, expires <= now { continue }
            let rank = cookie.name == "SAPISID" ? 1 : 0
            let expires = cookie.expiresDate ?? .distantPast
            if let current = best {
                if rank > current.rank || (rank == current.rank && expires > current.expires) {
                    best = (cookie, rank, expires)
                }
            } else {
                best = (cookie, rank, expires)
            }
        }
        return best?.cookie
    }

    /// Deletes every `youtube.com` and `google.com` cookie from the default
    /// (persistent) website data store shared with the sign-in `WKWebView`.
    static func clearYouTubeCookies() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await allCookies()
        for cookie in cookies
        where isYouTubeCookieDomain(cookie.domain) || isGoogleCookieDomain(cookie.domain) {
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
private final class YouTubeSignInSheet: NSObject, WKNavigationDelegate, WKUIDelegate, UIAdaptivePresentationControllerDelegate {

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

    private static let safariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    func present(from presenter: UIViewController) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.default()
        // Google sign-in can open popup windows; allow them to reach the UI
        // delegate below (loaded in the same web view).
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // A full mobile Safari UA: Google's account page refuses sign-in from
        // embedded web views whose UA lacks the Safari token ("This browser or
        // app may not be secure").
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
        titleLabel.text = "YouTube Music"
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
        webView.load(URLRequest(url: YouTubeAuthDefaults.signInURL))
    }

    @objc private func cancelTapped() {
        cancel()
    }

    func cancel() {
        guard !isCancelled, !isDismissed else { return }
        isCancelled = true
        wake()
    }

    /// Reloads the sign-in page after a rejected cookie was deleted, so the
    /// login form is shown instead of the stale authenticated session.
    func reloadSignInPage() {
        guard !isClosed else { return }
        webView?.load(URLRequest(url: YouTubeAuthDefaults.signInURL))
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

    /// Google sign-in can call `window.open` (popup). Return a child WKWebView
    /// (built with the supplied configuration) in its own sheet so the popup
    /// keeps its `window.opener` link and can close itself when done.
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
