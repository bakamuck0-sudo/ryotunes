import Foundation
import Observation

// MARK: - Auth model

/// Persisted TIDAL authorization (device-code OAuth).
///
/// Stored as a snake_case JSON blob under the `tidal_auth` settings key,
/// matching Go `Auth` in `internal/provider/tidal/auth.go` field for field:
/// `{"access_token", "refresh_token"?, "expires_at", "user_id",
/// "country_code", "entitlement", "username"?, "profile_name"?}`.
struct TidalAuth: Codable, Equatable, Sendable {
    let accessToken: String        // access_token
    let refreshToken: String?      // refresh_token
    let expiresAt: Int64           // expires_at (unix seconds)
    let userID: UInt64             // user_id
    let countryCode: String        // country_code (default "US")
    let entitlement: String        // "standard" | "hires"
    let username: String?          // username
    let profileName: String?       // profile_name

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresAt = "expires_at"
        case userID = "user_id"
        case countryCode = "country_code"
        case entitlement
        case username
        case profileName = "profile_name"
    }

    /// A session is reusable only with a non-empty refresh token (Go
    /// `reusableAuth`); an access-token-only blob is signed out.
    var isReusable: Bool {
        guard let refreshToken else { return false }
        return !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True at or within the 60 s expiry margin (`expiresAt <= now + 60`).
    var isExpired: Bool {
        Self.expired(expiresAt: expiresAt, now: Int64(Date().timeIntervalSince1970))
    }

    /// Pure expiry check (Go `tokenExpired`).
    static func expired(expiresAt: Int64, now: Int64) -> Bool {
        expiresAt <= now + TidalAuthDefaults.expiryMargin
    }

    /// Copy with a new profile name (sign-in fills it from `/users/{uid}`).
    func withProfileName(_ profileName: String?) -> TidalAuth {
        TidalAuth(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            userID: userID,
            countryCode: countryCode,
            entitlement: entitlement,
            username: username,
            profileName: profileName
        )
    }
}

/// TIDAL device-code sign-in challenge shown to the user while polling.
struct TidalDeviceCode: Equatable, Sendable {
    let deviceCode: String
    let userCode: String
    /// Verification page, always `https://…` (prefixed when TIDAL sent it bare).
    let verificationURI: String
    /// Complete verification link when TIDAL sent one (preferred by the UI).
    let verificationURIComplete: String?
    /// Seconds until the code expires (default 300).
    let expiresIn: Int
    /// Polling interval in seconds (>= 1).
    let interval: Int

    /// Link the UI should open: the complete URI when present, else the plain one.
    var verificationLink: String { verificationURIComplete ?? verificationURI }
}

/// Constants for the TIDAL device-code flow and API access.
enum TidalAuthDefaults {
    static let settingsKey = "tidal_auth"
    static let authBase = URL(string: "https://auth.tidal.com")!
    static let apiBase = URL(string: "https://api.tidal.com/v1")!
    static let deviceAuthorizationPath = "/v1/oauth2/device_authorization"
    static let tokenPath = "/v1/oauth2/token"
    static let scope = "r_usr w_usr"
    static let clientID = "fX2JxdmntZWK0ixT"
    static let clientSecret = "1Nn9AfDAjxrgJFJbKNWLeAyKGVGmINuXPPLHVXAvxAg="
    /// Access tokens are refreshed once they are this close to expiry.
    static let expiryMargin: Int64 = 60
    static let defaultExpiresIn: Int64 = 3600
    static let defaultDeviceCodeExpiresIn = 300
    static let defaultPollInterval = 2
    static let defaultCountryCode = "US"
    static let defaultEntitlement = "standard"
    static let userAgent = "Ryotunes/1.0.0 (iOS)"
}

// MARK: - Wire models

/// Raw `POST /v1/oauth2/device_authorization` response.
struct TidalDeviceAuthorizationResponse: Decodable, Equatable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let verificationURIComplete: String?
    let expiresIn: Int?
    let interval: Int?

    enum CodingKeys: String, CodingKey {
        case deviceCode
        case userCode
        case verificationURI = "verificationUri"
        case verificationURIComplete = "verificationUriComplete"
        case expiresIn
        case interval
    }

    /// Applies the contract defaults: `expiresIn` 300, `interval` >= 1 and an
    /// `https://` prefix on bare verification links.
    func makeDeviceCode() throws -> TidalDeviceCode {
        let device = deviceCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = userCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let uri = verificationURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !device.isEmpty, !user.isEmpty, !uri.isEmpty else {
            throw ProviderError.decoding("TIDAL device authorization response was incomplete")
        }
        var complete: String?
        if let raw = verificationURIComplete?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            complete = Self.link(raw)
        }
        return TidalDeviceCode(
            deviceCode: device,
            userCode: user,
            verificationURI: Self.link(uri),
            verificationURIComplete: complete,
            expiresIn: max(1, expiresIn ?? TidalAuthDefaults.defaultDeviceCodeExpiresIn),
            interval: max(1, interval ?? TidalAuthDefaults.defaultPollInterval)
        )
    }

    /// Prefixes bare hosts with `https://` (Go: `!strings.HasPrefix(x, "http")`).
    static func link(_ raw: String) -> String {
        raw.hasPrefix("http") ? raw : "https://" + raw
    }
}

/// Raw OAuth token response (device-code success or refresh).
struct TidalTokenResponse: Decodable, Equatable, Sendable {
    struct User: Decodable, Equatable, Sendable {
        let userID: UInt64?
        let countryCode: String?
        let username: String?

        enum CodingKeys: String, CodingKey {
            case userID = "userId"
            case countryCode
            case username
        }
    }

    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int64?
    let user: User?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case user
    }
}

/// Outcome of one device-code token poll.
enum TidalTokenPollOutcome: Equatable, Sendable {
    case success(TidalTokenResponse)
    case pending(slowDown: Bool)
    case expired
    case failure(status: Int, code: String, description: String)
}

/// Errors specific to the TIDAL device-code sign-in flow.
enum TidalAuthError: Error, LocalizedError, Equatable, Sendable {
    /// The code expired (or the poll timed out) before it was approved.
    case codeExpired

    var errorDescription: String? {
        switch self {
        case .codeExpired:
            return "The TIDAL code expired before it was approved."
        }
    }
}

// MARK: - Auth controller

/// Owns the TIDAL sign-in state (`tidal_auth` settings key) and runs the
/// device-code OAuth flow.
///
/// `startSignIn()` requests a device code (`POST /v1/oauth2/device_authorization`)
/// and publishes it as `pendingCode` for the UI. `pollForToken()` polls
/// `POST /v1/oauth2/token` every `interval` seconds until the code is approved
/// (`authorization_pending` keeps polling, `slow_down` adds 5 s to the
/// interval, `expired_token` stops with `TidalAuthError.codeExpired`), then
/// adopts the token, fills `profileName` from `GET /users/{uid}` and persists
/// the session. `cancelSignIn()`/`signOut()` stop a poll in progress.
///
/// Mirrors Go `internal/provider/tidal/auth.go` (`deviceFlow`, `pollToken`,
/// `adoptToken`, `completeSignIn`, `ensureFresh`).
@MainActor
@Observable
final class TidalAuthController {

    private(set) var auth: TidalAuth?
    private(set) var pendingCode: TidalDeviceCode?
    private(set) var isSigningIn: Bool = false

    var isSignedIn: Bool { auth != nil }

    var displayName: String? {
        if let name = auth?.profileName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let name = auth?.username?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return nil
    }

    private let settings: SettingsStore
    private let session: URLSession
    /// Test seam: replaces the poll wait entirely (nil uses the built-in
    /// generation-aware wait).
    private let sleep: (@Sendable (TimeInterval) async throws -> Void)?

    /// Bumped by every start/cancel/sign-out so an in-flight poll or device
    /// code request from an older flow cannot install state.
    @ObservationIgnored private var pollGeneration: UInt64 = 0

    /// Loads the persisted `tidal_auth` blob (dropping blobs without a
    /// non-empty refresh token).
    ///
    /// - Parameters:
    ///   - settings: Settings store backing `tidal_auth`.
    ///   - session: Session used for the OAuth endpoints and the profile
    ///     lookup (injectable for tests; defaults to `URLSession.shared`).
    ///   - sleep: Test seam replacing the poll wait (defaults to nil: the
    ///     built-in wait wakes promptly when `cancelSignIn()`/`signOut()` runs).
    init(
        settings: SettingsStore,
        session: URLSession = .shared,
        sleep: (@Sendable (TimeInterval) async throws -> Void)? = nil
    ) {
        self.settings = settings
        self.session = session
        self.sleep = sleep
        self.auth = Self.loadAuth(from: settings)
    }

    // MARK: - State

    /// The stored auth (may be near expiry; the client refreshes it).
    func currentAuth() -> TidalAuth? {
        auth
    }

    /// Test seam: installs `auth` as the current session and persists it.
    func adopt(_ auth: TidalAuth) {
        persist(auth)
    }

    /// Adopts a new or refreshed auth and writes it through to `tidal_auth`.
    /// A non-reusable auth (no refresh token) is never installed.
    func persist(_ auth: TidalAuth) {
        guard auth.isReusable else {
            signOut()
            return
        }
        self.auth = auth
        guard let data = try? JSONEncoder().encode(auth),
              let raw = String(data: data, encoding: .utf8) else {
            return
        }
        try? settings.set(raw, for: TidalAuthDefaults.settingsKey)
    }

    /// Clears `tidal_auth` and any sign-in in progress.
    func signOut() {
        cancelSignIn()
        clearAuth()
    }

    /// TIDAL rejected the refresh token (`invalid_grant`/`access_denied`):
    /// drop the stored session so the UI flips back to signed out.
    func handleRejected() {
        DiagLog.shared.warn(source: "auth", target: "tidal", "Session rejected; signed out")
        clearAuth()
    }

    /// Stops polling, clears the pending code and marks sign-in finished.
    func cancelSignIn() {
        pollGeneration &+= 1
        pendingCode = nil
        isSigningIn = false
    }

    private func clearAuth() {
        auth = nil
        try? settings.set(nil, for: TidalAuthDefaults.settingsKey)
    }

    /// Loads `tidal_auth`, deleting blobs that are not reusable (Go `New`).
    nonisolated static func loadAuth(from settings: SettingsStore) -> TidalAuth? {
        guard let raw = settings.string(TidalAuthDefaults.settingsKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(TidalAuth.self, from: data) else {
            return nil
        }
        guard decoded.isReusable else {
            try? settings.set(nil, for: TidalAuthDefaults.settingsKey)
            return nil
        }
        return decoded
    }

    // MARK: - Sign-in

    /// Starts the device-code flow: `POST /v1/oauth2/device_authorization`
    /// with the device client id and `scope`, then publishes the decoded
    /// `pendingCode` for the UI to show.
    func startSignIn() async throws {
        pollGeneration &+= 1
        let generation = pollGeneration
        isSigningIn = true
        pendingCode = nil
        do {
            let code = try await requestDeviceCode()
            guard generation == pollGeneration, isSigningIn else {
                throw CancellationError()
            }
            pendingCode = code
        } catch {
            if generation == pollGeneration {
                pendingCode = nil
                isSigningIn = false
            }
            throw error
        }
    }

    /// Polls `POST /v1/oauth2/token` every `interval` seconds until the user
    /// approves the code, the code expires, or the poll is cancelled.
    ///
    /// - Throws: `CancellationError` when the task is cancelled or
    ///   `cancelSignIn()`/`signOut()` ran; `TidalAuthError.codeExpired` on
    ///   `expired_token` or when `expiresIn` elapses; `ProviderError.offline`
    ///   for transport/5xx failures; `ProviderError.http(status)` for other
    ///   token endpoint errors; `ProviderError.decoding` when TIDAL returns no
    ///   reusable session.
    func pollForToken() async throws {
        guard let code = pendingCode, isSigningIn else {
            throw CancellationError()
        }
        let generation = pollGeneration
        let deadline = Date().addingTimeInterval(TimeInterval(max(1, code.expiresIn)))
        var interval = TimeInterval(max(1, code.interval))
        defer {
            if generation == pollGeneration {
                pendingCode = nil
                isSigningIn = false
            }
        }

        while true {
            try Task.checkCancellation()
            guard generation == pollGeneration, isSigningIn, pendingCode != nil else {
                throw CancellationError()
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw TidalAuthError.codeExpired
            }
            try await waitForNextPoll(min(interval, remaining))
            try Task.checkCancellation()
            guard generation == pollGeneration, isSigningIn, pendingCode != nil else {
                throw CancellationError()
            }

            let outcome = try await pollOnce(deviceCode: code.deviceCode)
            try Task.checkCancellation()
            guard generation == pollGeneration, isSigningIn, pendingCode != nil else {
                throw CancellationError()
            }

            switch outcome {
            case .pending(let slowDown):
                if slowDown {
                    // RFC 8628: a slow_down answer adds 5 s to the interval.
                    interval += 5
                }
                if Date() >= deadline {
                    throw TidalAuthError.codeExpired
                }
            case .expired:
                throw TidalAuthError.codeExpired
            case .failure(let status, _, _):
                if (500..<600).contains(status) {
                    throw ProviderError.offline
                }
                throw ProviderError.http(status)
            case .success(let token):
                try await completeSignIn(token: token, generation: generation)
                return
            }
        }
    }

    /// Waits until the next token poll. The injected `sleep` seam (tests)
    /// replaces the wait; otherwise the wait runs in short slices and throws
    /// `CancellationError` as soon as `cancelSignIn()`/`signOut()` bumps the
    /// generation, so a poll stops promptly even with a long interval.
    private func waitForNextPoll(_ seconds: TimeInterval) async throws {
        if let sleep {
            try await sleep(seconds)
            return
        }
        let generation = pollGeneration
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            try Task.checkCancellation()
            guard generation == pollGeneration else {
                throw CancellationError()
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return }
            let slice = min(remaining, 0.2)
            try await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
        }
    }

    private func completeSignIn(token: TidalTokenResponse, generation: UInt64) async throws {
        guard !token.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderError.decoding("TIDAL returned an empty access token")
        }
        var resolved = Self.adoptToken(
            token,
            entitlement: TidalAuthDefaults.defaultEntitlement,
            prior: nil
        )
        guard resolved.isReusable else {
            throw ProviderError.decoding("TIDAL did not return a reusable session")
        }
        if resolved.userID != 0 {
            // Profile lookup is best effort (Go `completeSignIn` ignores errors).
            if let profileName = try? await Self.fetchProfileName(
                userID: resolved.userID,
                countryCode: resolved.countryCode,
                accessToken: resolved.accessToken,
                session: session
            ) {
                resolved = resolved.withProfileName(profileName)
            }
        }
        try Task.checkCancellation()
        guard generation == pollGeneration, isSigningIn else {
            throw CancellationError()
        }
        persist(resolved)
        pendingCode = nil
        isSigningIn = false
    }

    // MARK: - Device-code and token requests

    nonisolated static func deviceAuthorizationRequest() -> URLRequest {
        var request = URLRequest(url: TidalURL.endpoint(
            base: TidalAuthDefaults.authBase,
            path: TidalAuthDefaults.deviceAuthorizationPath
        ))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(TidalAuthDefaults.userAgent, forHTTPHeaderField: "User-Agent")
        let form = [
            "client_id": TidalAuthDefaults.clientID,
            "scope": TidalAuthDefaults.scope
        ]
        request.httpBody = Data(TidalURL.formEncode(form).utf8)
        return request
    }

    nonisolated static func tokenPollRequest(deviceCode: String) -> URLRequest {
        var request = URLRequest(url: TidalURL.endpoint(
            base: TidalAuthDefaults.authBase,
            path: TidalAuthDefaults.tokenPath
        ))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(TidalAuthDefaults.userAgent, forHTTPHeaderField: "User-Agent")
        let form: [String: String] = [
            "client_id": TidalAuthDefaults.clientID,
            "client_secret": TidalAuthDefaults.clientSecret,
            "device_code": deviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "scope": TidalAuthDefaults.scope
        ]
        request.httpBody = Data(TidalURL.formEncode(form).utf8)
        return request
    }

    private func requestDeviceCode() async throws -> TidalDeviceCode {
        let (data, http) = try await sendAuth(Self.deviceAuthorizationRequest())
        switch http.statusCode {
        case 200..<300:
            return try Self.decodeDeviceAuthorization(data)
        case 500..<600:
            throw ProviderError.offline
        default:
            throw ProviderError.http(http.statusCode)
        }
    }

    private func pollOnce(deviceCode: String) async throws -> TidalTokenPollOutcome {
        let (data, http) = try await sendAuth(Self.tokenPollRequest(deviceCode: deviceCode))
        return Self.decodeTokenPoll(status: http.statusCode, body: data)
    }

    private func sendAuth(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.offline
            }
            return (data, http)
        } catch let error as ProviderError {
            throw error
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
    }

    /// Fetches `profileName` from `GET /users/{uid}?countryCode=`; returns nil
    /// for blank names and any non-2xx/unreadable response.
    nonisolated static func fetchProfileName(
        userID: UInt64,
        countryCode: String,
        accessToken: String,
        session: URLSession
    ) async throws -> String? {
        let url = TidalURL.apiURL(
            base: TidalAuthDefaults.apiBase,
            path: "/users/\(userID)",
            query: [:],
            countryCode: countryCode
        )
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(TidalAuthDefaults.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        struct Profile: Decodable {
            let profileName: String?
        }
        guard let profile = try? JSONDecoder().decode(Profile.self, from: data) else {
            return nil
        }
        let trimmed = profile.profileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Pure decoding helpers (unit-tested)

    /// Decodes a device_authorization response into a `TidalDeviceCode`.
    nonisolated static func decodeDeviceAuthorization(_ data: Data) throws -> TidalDeviceCode {
        let response: TidalDeviceAuthorizationResponse
        do {
            response = try JSONDecoder().decode(TidalDeviceAuthorizationResponse.self, from: data)
        } catch {
            throw ProviderError.decoding(String(describing: error))
        }
        return try response.makeDeviceCode()
    }

    /// Classifies one token-poll HTTP response (Go `pollToken`): 2xx decodes
    /// the token; `authorization_pending`/`slow_down` keep polling (slow_down
    /// flagged separately); `expired_token` (or any "expired") is `.expired`;
    /// anything else is a failure with the OAuth `error`/`error_description`.
    nonisolated static func decodeTokenPoll(status: Int, body: Data) -> TidalTokenPollOutcome {
        if (200..<300).contains(status) {
            do {
                return .success(try JSONDecoder().decode(TidalTokenResponse.self, from: body))
            } catch {
                return .failure(status: status, code: "", description: "TIDAL returned an unreadable token response")
            }
        }
        let raw = String(data: body, encoding: .utf8) ?? ""
        let lower = raw.lowercased()
        if lower.contains("slow_down") {
            return .pending(slowDown: true)
        }
        if lower.contains("authorization_pending") {
            return .pending(slowDown: false)
        }
        if lower.contains("expired_token") || lower.contains("expired") {
            return .expired
        }
        var code = ""
        var description = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
            if let parsedCode = object["error"] as? String {
                code = parsedCode
            }
            if let parsedDescription = object["error_description"] as? String {
                description = parsedDescription
            }
        }
        return .failure(status: status, code: code, description: description)
    }

    /// Builds the next `TidalAuth` from a token response, mirroring Go
    /// `adoptToken`: `expiresAt = now + expires_in` (default 3600), country
    /// default "US", fields carried over from `prior` for refreshes, and a
    /// missing or blank `refresh_token` keeps the prior token.
    nonisolated static func adoptToken(
        _ token: TidalTokenResponse,
        entitlement: String,
        prior: TidalAuth? = nil,
        now: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> TidalAuth {
        let expiresIn = token.expiresIn ?? TidalAuthDefaults.defaultExpiresIn
        var refreshToken = token.refreshToken
        var userID: UInt64 = 0
        var countryCode = TidalAuthDefaults.defaultCountryCode
        var username: String?
        var profileName: String?
        if let prior {
            userID = prior.userID
            countryCode = prior.countryCode
            username = prior.username
            profileName = prior.profileName
            if refreshToken == nil || refreshToken!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                refreshToken = prior.refreshToken
            }
        }
        if let user = token.user {
            if let id = user.userID {
                userID = id
            }
            if let code = user.countryCode, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                countryCode = code
            }
            if let name = user.username {
                username = name
            }
        }
        if countryCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            countryCode = TidalAuthDefaults.defaultCountryCode
        }
        if let refresh = refreshToken, refresh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refreshToken = nil
        }
        return TidalAuth(
            accessToken: token.accessToken,
            refreshToken: refreshToken,
            expiresAt: now + expiresIn,
            userID: userID,
            countryCode: countryCode,
            entitlement: entitlement,
            username: username,
            profileName: profileName
        )
    }
}
