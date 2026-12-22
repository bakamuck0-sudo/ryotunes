import Dispatch
import Foundation
import JavaScriptCore

/// Thread-safe box used to hand a `String?` back from the evaluation worker
/// thread to `evaluateWithTimeout` without sharing mutable state.
private final class YTEvaluationResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func store(_ result: String?) {
        lock.lock()
        value = result
        lock.unlock()
    }

    func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// MARK: - Analysis result

/// Result of analysing a YouTube player `base.js` bundle.
struct YTPlayerAnalysis: Sendable, Equatable {
    /// `signatureTimestamp` (sts) sent in `playbackContext`; 0 when missing.
    let sts: Int
    let sigName: String?
    let nName: String?
    /// Self-contained JS source defining `_sig` (nil when not found).
    let sigSource: String?
    /// Self-contained JS source defining `_n` (nil when not found).
    let nSource: String?
}

/// A fetched/analysed player script (kept in memory + on disk).
struct YTPlayerScript: Sendable {
    let hash: String
    let loadedAt: Date
    let js: String
    let analysis: YTPlayerAnalysis

    var sts: Int { analysis.sts }
    var sigSource: String { analysis.sigSource ?? "" }
    var nSource: String { analysis.nSource ?? "" }
}

// MARK: - Cipher solver

/// Fetches, caches and evaluates YouTube's player cipher JavaScript.
///
/// Mirrors Go `internal/provider/youtube/cipher.go`:
///
/// 1. `GET https://www.youtube.com/iframe_api` → regex `player\\?/([0-9A-Za-z_-]+)`
/// 2. `GET https://www.youtube.com/s/player/<hash>/player_ias.vflset/en_GB/base.js`
/// 3. cache under `LocalPaths.dataRoot/CipherCache/` (`current_hash.txt` +
///    `player_<hash>.js`, 6 h TTL); on evaluation failure invalidate and retry
///    once with a fresh download.
/// 4. extract `signatureTimestamp` (sts), the sig function name and the `n`
///    function name, assemble a small source containing the function plus the
///    `X.` helper declarations it references, and run it in JavaScriptCore.
///
/// The Go code uses goja and a fresh VM per call; this port creates a fresh
/// `JSContext` per evaluation in `evaluate(...)`, so no non-Sendable
/// JavaScriptCore object is ever stored in the actor.
///
/// Note on globals: like Go, only declarations directly referenced as `X.` in
/// the extracted function are pulled in (`var X={…}` / `function X(…)`).
/// If a future player build moves helper tables into top-level arrays
/// (`var XX=[…]`) that the helpers index into, `extractDeclaration` would need
/// an additional `=\s*\[` pattern and a `X[` reference scan; the Go approach
/// (and this port) does not capture those today.
actor YouTubeCipherSolver {

    static let playerUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let iframeAPIURL = URL(string: "https://www.youtube.com/iframe_api")!
    static let cacheTTL: TimeInterval = 6 * 60 * 60
    /// Hard per-evaluation timeout (a bad player bundle must not wedge the solver).
    static let evaluationTimeout: TimeInterval = 5

    // MARK: Regex patterns (mirror cipher.go)

    static let playerHashPatterns = [
        #"player\\?/([0-9A-Za-z_-]+)\\?/"#,
        #"/s/player/([0-9A-Za-z_-]+)/"#
    ]
    static let stsPattern = #"(?:signatureTimestamp|sts)"?\s*[:=]\s*(\d{4,})"#
    static let playerHashValidPattern = #"^[0-9A-Za-z_-]+$"#
    static let sigNamePatterns = [
        #"\.sig\|\|([A-Za-z_$][\w$]*)\("#,
        #"["']signature["']\s*,\s*([A-Za-z_$][\w$]*)\("#,
        #"\.set\([^,]+,\s*([A-Za-z_$][\w$]*)\("#
    ]
    static let nNamePatterns = [
        #"\.get\(["']n["']\)\)\s*&&\s*\([^=]+\s*=\s*([A-Za-z_$][\w$]*)\("#,
        #"\bn\s*&&\s*\([^=]+\s*=\s*([A-Za-z_$][\w$]*)\("#
    ]
    static let helperReferencePattern = #"([A-Za-z_$][\w$]*)\."#

    private let session: URLSession
    private let cacheDirectory: URL
    private let now: @Sendable () -> Date
    private var loaded: YTPlayerScript?

    /// - Parameters:
    ///   - session: Injectable session (tests pass a `URLProtocol` stub);
    ///     defaults to an ephemeral 30 s session.
    ///   - cacheDirectory: Where `current_hash.txt` and `player_<hash>.js` live.
    ///   - now: Clock used for the 6 h cache TTL (injectable for tests).
    init(
        session: URLSession? = nil,
        cacheDirectory: URL = LocalPaths.dataRoot.appendingPathComponent("CipherCache", isDirectory: true),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session ?? YouTubeCipherSolver.makeDefaultSession()
        self.cacheDirectory = cacheDirectory
        self.now = now
    }

    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }

    // MARK: - Public API

    /// Current `signatureTimestamp` (sts) for `playbackContext`.
    func signatureTimestamp() async throws -> Int {
        let script = try await ensureScript(force: false)
        guard script.sts > 0 else {
            throw ProviderError.decoding("YouTube signatureTimestamp not found")
        }
        return script.sts
    }

    /// Deciphers the `s` value of a `signatureCipher` / `cipher` payload.
    func solveSignature(_ input: String) async throws -> String {
        try await run(useSignature: true, input: input)
    }

    /// Transforms the `n` query parameter of a stream URL.
    func transformN(_ input: String) async throws -> String {
        try await run(useSignature: false, input: input)
    }

    /// Test seam: adopt an already-available player JS bundle without
    /// touching the network or the disk cache.
    @discardableResult
    func adoptPlayerJS(_ js: String, hash: String = "test", loadedAt: Date? = nil) -> YTPlayerAnalysis {
        let analysis = Self.analyze(js: js)
        loaded = YTPlayerScript(hash: hash, loadedAt: loadedAt ?? now(), js: js, analysis: analysis)
        return analysis
    }

    // MARK: - Evaluation

    private func run(useSignature: Bool, input: String) async throws -> String {
        let exportName = useSignature ? "_sig" : "_n"
        let script = try await ensureScript(force: false)
        let source = useSignature ? script.sigSource : script.nSource
        if !source.isEmpty, let output = Self.evaluateWithTimeout(source: source, functionName: exportName, input: input) {
            return output
        }
        // Evaluation failed or timed out (missing export, JS exception, stale
        // player JS): invalidate the cache and retry once with a freshly
        // fetched bundle.
        invalidate()
        let fresh = try await ensureScript(force: true)
        let freshSource = useSignature ? fresh.sigSource : fresh.nSource
        guard !freshSource.isEmpty else {
            throw ProviderError.decoding("YouTube player JS transform not found")
        }
        guard let output = Self.evaluateWithTimeout(source: freshSource, functionName: exportName, input: input) else {
            throw ProviderError.decoding("YouTube cipher evaluation failed")
        }
        return output
    }

    /// Evaluates an assembled cipher source and calls `functionName(input)`.
    /// Returns nil when the script throws, the function is missing, or the
    /// result is not a string.
    static func evaluate(source: String, functionName: String, input: String) -> String? {
        let context: JSContext = JSContext()
        context.exceptionHandler = { _, _ in }
        _ = context.evaluateScript(source)
        guard let function = context.objectForKeyedSubscript(functionName),
              !function.isUndefined,
              let result = function.call(withArguments: [input]),
              !result.isUndefined,
              !result.isNull,
              result.isString,
              let output = result.toString() else {
            return nil
        }
        return output
    }

    /// Runs `evaluate` on a worker thread and waits at most `timeout` seconds
    /// for it. A bad player bundle that loops forever is abandoned instead of
    /// wedging the actor; `nil` lets the caller invalidate the cache and retry
    /// once with a fresh download.
    static func evaluateWithTimeout(
        source: String,
        functionName: String,
        input: String,
        timeout: TimeInterval = YouTubeCipherSolver.evaluationTimeout
    ) -> String? {
        let box = YTEvaluationResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let output = YouTubeCipherSolver.evaluate(
                source: source,
                functionName: functionName,
                input: input
            )
            box.store(output)
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            return nil
        }
        return box.load()
    }

    // MARK: - Loading / caching

    private func ensureScript(force: Bool) async throws -> YTPlayerScript {
        if !force, let current = loaded, now().timeIntervalSince(current.loadedAt) < Self.cacheTTL {
            return current
        }
        if !force, let cached = readCachedScript() {
            loaded = cached
            return cached
        }
        let script = try await fetchScript()
        writeCache(script)
        loaded = script
        return script
    }

    private func fetchScript() async throws -> YTPlayerScript {
        let iframe = try await fetchText(from: Self.iframeAPIURL)
        guard let hash = Self.extractPlayerHash(fromIframe: iframe) else {
            throw ProviderError.decoding("YouTube player hash not found")
        }
        guard let jsURL = URL(string: "https://www.youtube.com/s/player/\(hash)/player_ias.vflset/en_GB/base.js") else {
            throw ProviderError.decoding("YouTube player URL invalid")
        }
        let js = try await fetchText(from: jsURL)
        let analysis = Self.analyze(js: js)
        guard analysis.sts > 0 else {
            throw ProviderError.decoding("YouTube signatureTimestamp not found")
        }
        return YTPlayerScript(hash: hash, loadedAt: now(), js: js, analysis: analysis)
    }

    private func fetchText(from url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue(Self.playerUserAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.offline
            }
            switch http.statusCode {
            case 200..<300:
                return String(decoding: data, as: UTF8.self)
            case 404:
                throw ProviderError.notFound
            case 500..<600:
                throw ProviderError.offline
            default:
                throw ProviderError.http(http.statusCode)
            }
        } catch let error as ProviderError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ProviderError.offline
        }
    }

    private func cacheURL(_ name: String) -> URL {
        cacheDirectory.appendingPathComponent(name, isDirectory: false)
    }

    private func readCachedScript() -> YTPlayerScript? {
        let hashURL = cacheURL("current_hash.txt")
        guard let hashData = try? Data(contentsOf: hashURL),
              let rawHash = String(data: hashData, encoding: .utf8) else {
            return nil
        }
        let hash = rawHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidPlayerHash(hash) else { return nil }
        let jsURL = cacheURL("player_\(hash).js")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: jsURL.path),
              let modified = attributes[.modificationDate] as? Date,
              now().timeIntervalSince(modified) < Self.cacheTTL,
              let data = try? Data(contentsOf: jsURL) else {
            return nil
        }
        let js = String(decoding: data, as: UTF8.self)
        let analysis = Self.analyze(js: js)
        guard analysis.sts > 0 else { return nil }
        return YTPlayerScript(hash: hash, loadedAt: modified, js: js, analysis: analysis)
    }

    private func writeCache(_ script: YTPlayerScript) {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try Data((script.hash + "\n").utf8).write(to: cacheURL("current_hash.txt"), options: .atomic)
            try Data(script.js.utf8).write(to: cacheURL("player_\(script.hash).js"), options: .atomic)
        } catch {
            // Cache writes are best effort; the in-memory script still works.
        }
    }

    private func invalidate() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: cacheURL("current_hash.txt"))
        if let hash = loaded?.hash, Self.isValidPlayerHash(hash) {
            try? fileManager.removeItem(at: cacheURL("player_\(hash).js"))
        }
        loaded = nil
    }

    // MARK: - Pure extraction helpers (unit-tested)

    static func firstMatch(_ pattern: String, in text: String, group: Int = 1) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > group else {
            return nil
        }
        let range = match.range(at: group)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    static func allMatches(_ pattern: String, in text: String, group: Int = 1) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { match in
            guard match.numberOfRanges > group else { return nil }
            let range = match.range(at: group)
            guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
            return String(text[swiftRange])
        }
    }

    static func isValidPlayerHash(_ hash: String) -> Bool {
        !hash.isEmpty && hash.range(of: playerHashValidPattern, options: .regularExpression) != nil
    }

    static func extractPlayerHash(fromIframe iframe: String) -> String? {
        for pattern in playerHashPatterns {
            if let hash = firstMatch(pattern, in: iframe), isValidPlayerHash(hash) {
                return hash
            }
        }
        return nil
    }

    static func extractSignatureTimestamp(fromJS js: String) -> Int? {
        guard let raw = firstMatch(stsPattern, in: js) else { return nil }
        return Int(raw)
    }

    static func firstPatternName(in js: String, patterns: [String]) -> String? {
        for pattern in patterns {
            if let name = firstMatch(pattern, in: js) {
                return name
            }
        }
        return nil
    }

    static func signatureFunctionName(fromJS js: String) -> String? {
        firstPatternName(in: js, patterns: sigNamePatterns)
    }

    static func nFunctionName(fromJS js: String) -> String? {
        firstPatternName(in: js, patterns: nNamePatterns)
    }

    /// Full analysis of a player JS bundle.
    static func analyze(js: String) -> YTPlayerAnalysis {
        let sts = extractSignatureTimestamp(fromJS: js) ?? 0
        var sigName: String?
        var sigSource: String?
        if let name = signatureFunctionName(fromJS: js) {
            sigName = name
            sigSource = transformSource(js: js, name: name, export: "_sig")
        }
        var nName: String?
        var nSource: String?
        if let name = nFunctionName(fromJS: js) {
            nName = name
            nSource = transformSource(js: js, name: name, export: "_n")
        }
        return YTPlayerAnalysis(sts: sts, sigName: sigName, nName: nName, sigSource: sigSource, nSource: nSource)
    }

    /// Builds a standalone script that defines `export` (`_sig` / `_n`) as the
    /// named player function plus the `X.` helper declarations it references.
    static func transformSource(js: String, name: String, export: String) -> String? {
        guard let declaration = extractDeclaration(js: js, name: name) else { return nil }
        var helpers = ""
        var seen = Set<String>()
        for helper in allMatches(helperReferencePattern, in: declaration) {
            if helper == name || seen.contains(helper) { continue }
            if let source = extractDeclaration(js: js, name: helper) {
                seen.insert(helper)
                helpers += source + ";"
            }
        }
        return helpers + declaration + ";var " + export + "=" + name + ";"
    }

    /// Extracts a top-level function or object-literal declaration by name,
    /// using brace matching that ignores braces inside string literals.
    static func extractDeclaration(js: String, name: String) -> String? {
        let quoted = NSRegularExpression.escapedPattern(for: name)
        let patterns = [
            #"(?:var\s+)?"# + quoted + #"\s*=\s*function\s*\([^)]*\)\s*\{"#,
            #"function\s+"# + quoted + #"\s*\([^)]*\)\s*\{"#,
            #"(?:var\s+)?"# + quoted + #"\s*=\s*\{"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = js as NSString
            guard let match = regex.firstMatch(in: js, options: [], range: NSRange(location: 0, length: ns.length)),
                  let matchRange = Range(match.range, in: js) else {
                continue
            }
            guard let brace = js[matchRange].firstIndex(of: "{"),
                  let end = matchingBrace(in: js, from: brace) else {
                continue
            }
            let source = String(js[matchRange.lowerBound...end])
            if source.hasPrefix("function ") {
                return source
            }
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("var ") {
                return trimmed
            }
            return "var " + trimmed
        }
        return nil
    }

    /// Returns the index of the `}` matching the `{` at `start`, skipping
    /// quoted strings (single, double and template quotes).
    static func matchingBrace(in source: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var quote: Character?
        var escaped = false
        var index = start
        while index < source.endIndex {
            let character = source[index]
            if let activeQuote = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == activeQuote {
                    quote = nil
                }
            } else if character == "'" || character == "\"" || character == "`" {
                quote = character
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }
            index = source.index(after: index)
        }
        return nil
    }
}
