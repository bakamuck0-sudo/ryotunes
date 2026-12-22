import Foundation

// MARK: - Tolerant JSON access
//
// InnerTube responses are deeply nested `[String: Any]` trees decoded with
// `JSONSerialization`. These helpers keep casts out of the parser and tolerate
// the shapes YouTube actually sends (numbers where strings are expected,
// absent keys, NSNull).

enum YTJSON {
    static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = string(value), !text.isEmpty else { return nil }
        return text
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let value = value as? Int { return value }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let text = value as? String { return Double(text) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }
}

// MARK: - Ordered JSON walk
//
// Mirrors Go `walkMapsOrdered` in `parser.go`: visit a map, then recurse into
// its children with sorted keys; arrays are visited in element order. This
// keeps parse results deterministic (and matches Go's ordered helpers).

enum YTWalk {
    static func ordered(_ value: Any?, _ visit: ([String: Any]) -> Void) {
        guard let value else { return }
        walk(value, visit)
    }

    private static func walk(_ value: Any, _ visit: ([String: Any]) -> Void) {
        if let map = value as? [String: Any] {
            visit(map)
            for key in map.keys.sorted() {
                if let child = map[key] {
                    walk(child, visit)
                }
            }
        } else if let list = value as? [Any] {
            for child in list {
                walk(child, visit)
            }
        }
    }
}

// MARK: - Artwork

/// Thumbnail URL handling. YouTube ships small cover links (`yt3`/`lh3`
/// googleusercontent URLs carry a `=w60-h60-…` size suffix). Covers are
/// upgraded to a 544 px variant (mirrors Go `internal/client/art/size.go`);
/// `i.ytimg.com` video stills are already full-size and stay untouched.
enum YouTubeArt {
    static let coverSuffix = "=w544-h544-l90-rj"
    private static let upgradeHosts: Set<String> = [
        "yt3.googleusercontent.com",
        "lh3.googleusercontent.com"
    ]

    static func upgrade(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let components = URLComponents(string: trimmed),
              let host = components.host?.lowercased(),
              upgradeHosts.contains(host) else {
            return trimmed
        }
        var query = ""
        var base = trimmed
        if let question = base.firstIndex(of: "?") {
            query = String(base[question...])
            base = String(base[..<question])
        }
        if let equals = base.lastIndex(of: "="), let slash = base.lastIndex(of: "/"), equals > slash {
            base = String(base[..<equals])
        }
        return base + coverSuffix + query
    }
}

// MARK: - Durations

/// Parses YouTube's `m:ss` / `h:mm:ss` duration labels into seconds.
enum YouTubeDuration {
    private static let pattern = #"^(?:\d+:)?\d{1,2}:\d{2}$"#

    static func isDuration(_ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    static func seconds(_ text: String) -> Double? {
        guard isDuration(text) else { return nil }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 3 {
            return Double(parts[0] * 3600 + parts[1] * 60 + parts[2])
        }
        return Double(parts[0] * 60 + parts[1])
    }
}

// MARK: - Player formats

/// One entry of `streamingData.adaptiveFormats` / `streamingData.formats`
/// (mirrors Go `playerFormat` in `stream.go`).
struct YTPlayerFormat: Sendable, Equatable {
    let itag: Int
    let url: String
    let signatureCipher: String
    let cipher: String
    let mimeType: String
    let bitrate: Int
    let audioQuality: String
    let audioChannels: Int
    let contentLength: String

    init(
        itag: Int = 0,
        url: String = "",
        signatureCipher: String = "",
        cipher: String = "",
        mimeType: String = "",
        bitrate: Int = 0,
        audioQuality: String = "",
        audioChannels: Int = 0,
        contentLength: String = ""
    ) {
        self.itag = itag
        self.url = url
        self.signatureCipher = signatureCipher
        self.cipher = cipher
        self.mimeType = mimeType
        self.bitrate = bitrate
        self.audioQuality = audioQuality
        self.audioChannels = audioChannels
        self.contentLength = contentLength
    }

    init(dictionary: [String: Any]) {
        self.init(
            itag: YTJSON.int(dictionary["itag"]) ?? 0,
            url: YTJSON.string(dictionary["url"]) ?? "",
            signatureCipher: YTJSON.string(dictionary["signatureCipher"]) ?? "",
            cipher: YTJSON.string(dictionary["cipher"]) ?? "",
            mimeType: YTJSON.string(dictionary["mimeType"]) ?? "",
            bitrate: YTJSON.int(dictionary["bitrate"]) ?? 0,
            audioQuality: YTJSON.string(dictionary["audioQuality"]) ?? "",
            audioChannels: YTJSON.int(dictionary["audioChannels"]) ?? 0,
            contentLength: YTJSON.string(dictionary["contentLength"]) ?? ""
        )
    }

    /// Audio formats in Go's order: `adaptiveFormats` first, then `formats`.
    static func formats(from root: [String: Any]) -> [YTPlayerFormat] {
        let streaming = root["streamingData"] as? [String: Any] ?? [:]
        var formats: [YTPlayerFormat] = []
        for key in ["adaptiveFormats", "formats"] {
            guard let raw = streaming[key] as? [Any] else { continue }
            for item in raw {
                if let dictionary = item as? [String: Any] {
                    formats.append(YTPlayerFormat(dictionary: dictionary))
                }
            }
        }
        return formats
    }
}

// MARK: - Audio format selection (pure, unit-tested)

/// Picks the audio format AVPlayer can play.
///
/// Go's resolver ranks opus/webm first, but AVPlayer cannot play WebM/Opus,
/// so the iOS port only accepts `audio/mp4` (`mp4a`) AAC formats and prefers
/// YouTube's known AAC itags 141 (256k) > 140 (128k) > 139 (48k), then
/// audioQuality HIGH > MEDIUM > LOW, then bitrate. When no AAC format exists
/// the caller falls back to `streamingData.hlsManifestUrl` (or fails with
/// `.unavailable`); Opus formats are never returned.
enum YTFormatSelector {
    static func isAudio(_ format: YTPlayerFormat) -> Bool {
        format.mimeType.lowercased().hasPrefix("audio/") || format.audioChannels > 0
    }

    static func isMP4A(_ format: YTPlayerFormat) -> Bool {
        let mime = format.mimeType.lowercased()
        if mime.contains("opus") || mime.contains("webm") { return false }
        if mime.hasPrefix("video/") { return false }
        return mime.contains("audio/mp4") || mime.contains("mp4a") || mime.contains("mp4")
    }

    static func itagRank(_ itag: Int) -> Int {
        switch itag {
        case 141: return 4
        case 140: return 3
        case 139: return 2
        default: return 1
        }
    }

    static func audioQualityRank(_ quality: String) -> Int {
        let upper = quality.uppercased()
        if upper.contains("HIGH") { return 3 }
        if upper.contains("MEDIUM") { return 2 }
        if upper.contains("LOW") { return 1 }
        return 0
    }

    /// Best playable AAC (`audio/mp4` / `mp4a`) audio format, or nil.
    static func chooseAudioFormat(_ formats: [YTPlayerFormat]) -> YTPlayerFormat? {
        let candidates = formats.filter { isAudio($0) && isMP4A($0) }
        guard !candidates.isEmpty else { return nil }
        return candidates.sorted { lhs, rhs in
            let lr = itagRank(lhs.itag)
            let rr = itagRank(rhs.itag)
            if lr != rr { return lr > rr }
            let lq = audioQualityRank(lhs.audioQuality)
            let rq = audioQualityRank(rhs.audioQuality)
            if lq != rq { return lq > rq }
            return lhs.bitrate > rhs.bitrate
        }.first
    }
}

// MARK: - Stream URL helpers (pure, unit-tested)

/// Query-string helpers for `signatureCipher` payloads and googlevideo stream
/// URLs. Values are percent-encoded with RFC 3986 unreserved characters only
/// so base64 signatures containing `+`, `/` or `=` survive the round trip
/// (Foundation's `URLComponents.queryItems` leaves `+` literal, which a
/// form-decoding server would read as a space).
enum YTStreamURL {
    static func percentEncode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Parses `a=b&c=d` (or `?a=b…`), percent-decoding names and values.
    static func parseQuery(_ encoded: String) -> [String: String] {
        let trimmed = encoded.hasPrefix("?") ? String(encoded.dropFirst()) : encoded
        if let components = URLComponents(string: "?" + trimmed), let items = components.queryItems {
            var result: [String: String] = [:]
            for item in items {
                result[item.name] = item.value ?? ""
            }
            return result
        }
        var result: [String: String] = [:]
        for pair in trimmed.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first else { continue }
            let name = String(first).removingPercentEncoding ?? String(first)
            let value: String
            if parts.count > 1 {
                value = String(parts[1]).removingPercentEncoding ?? String(parts[1])
            } else {
                value = ""
            }
            result[name] = value
        }
        return result
    }

    static func queryValue(_ urlString: String, name: String) -> String? {
        guard let components = URLComponents(string: urlString) else { return nil }
        return components.queryItems?.first(where: { $0.name == name })?.value
    }

    /// Replaces (or appends) one query item, preserving the other parameters.
    static func setQueryValue(_ urlString: String, key: String, value: String) -> String? {
        guard var components = URLComponents(string: urlString) else { return nil }
        var pairs: [(String, String)] = []
        for item in components.queryItems ?? [] where item.name != key {
            pairs.append((item.name, item.value ?? ""))
        }
        pairs.append((key, value))
        components.percentEncodedQuery = pairs
            .map { percentEncode($0.0) + "=" + percentEncode($0.1) }
            .joined(separator: "&")
        return components.url?.absoluteString
    }

    /// `expire` query parameter (unix seconds) as a `Date`, or nil.
    static func expiry(from url: URL) -> Date? {
        expiry(fromURLString: url.absoluteString)
    }

    static func expiry(fromURLString urlString: String) -> Date? {
        guard let raw = queryValue(urlString, name: "expire"),
              let seconds = TimeInterval(raw), seconds > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: seconds)
    }
}
