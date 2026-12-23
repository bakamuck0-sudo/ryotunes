import Foundation

// MARK: - Link models (pass 8)

/// Pure parse result of a pasted YouTube link. Mirrors Go
/// `state.PlaylistLink` plus the single-track extension.
enum YouTubeLink: Equatable, Sendable {
    /// A playlist link: `id == "VL" + rawID`. `watch` marks a link that also
    /// names a video (`/watch` carrying `v=`, or a `youtu.be` short link).
    case playlist(id: String, rawID: String, watch: Bool)
    /// A single video link (`/watch?v=…` or `youtu.be/<id>` with no `list`).
    case track(videoID: String)
    /// A failure; `reason == "not-link"` means the input is plain query text.
    case failure(reason: String, message: String)
}

/// Pure parse result of a pasted Spotify link (mirrors Go
/// `state.SpotifyLink`).
enum SpotifyLink: Equatable, Sendable {
    /// A track, album, playlist or artist; `id == "spotify:<kind>:<id>"`.
    case item(kind: String, id: String)
    /// A failure; `reason == "not-link"` means the input is plain query text.
    case failure(reason: String, message: String)
}

// MARK: - Link parser

/// Parses pasted share links without fetching them. Ports Go
/// `internal/client/state/{playlist_link,spotify_link}.go`, adding track
/// links and a `"not-link"` failure for plain search text.
enum LinkParser {

    // MARK: - YouTube

    private static let playlistHosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com",
        "music.youtube.com", "youtu.be"
    ]

    static func parseYouTube(_ input: String) -> YouTubeLink {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return .failure(reason: "empty", message: "")
        }
        if text.utf8.count > 4096 {
            return .failure(reason: "invalid", message: "That link is too long.")
        }

        var rest = text
        if let parts = splitScheme(text) {
            let scheme = parts.scheme
            let afterColon = parts.rest
            let lower = scheme.lowercased()
            let bareHostPort = scheme.contains(".") && leadingDecimal(afterColon)
            if !bareHostPort {
                if lower != "http" && lower != "https" {
                    return .failure(reason: "scheme", message: "Only http and https links are supported.")
                }
                if !afterColon.hasPrefix("//") {
                    return .failure(reason: "invalid", message: "That does not look like a link.")
                }
                rest = String(afterColon.dropFirst(2))
            }
        } else if !looksLikeYouTubeLink(text) {
            return .failure(reason: "not-link", message: "")
        }

        let cut = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
        let authority: String
        let initialTail: String
        if let cut {
            authority = String(rest[..<cut])
            initialTail = String(rest[cut...])
        } else {
            authority = rest
            initialTail = ""
        }
        if authority.contains("@") {
            return .failure(reason: "invalid", message: "Paste a public share link without login details.")
        }
        var host = authority.lowercased()
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            if port.isEmpty || !port.unicodeScalars.allSatisfy({ isASCIIDigit($0) }) {
                return .failure(reason: "invalid", message: "That does not look like a link.")
            }
            host = String(host[..<colon])
        }
        if host.isEmpty || !isValidHost(host) {
            return .failure(reason: "invalid", message: "That does not look like a link.")
        }
        if !playlistHosts.contains(host) {
            return .failure(reason: "host", message: "Only YouTube and YouTube Music links are supported.")
        }

        var tail = initialTail
        if let hash = tail.firstIndex(of: "#") {
            tail = String(tail[..<hash])
        }
        var path = tail
        var query = ""
        if let question = tail.firstIndex(of: "?") {
            path = String(tail[..<question])
            query = String(tail[tail.index(after: question)...])
        }
        let params = parsePlaylistQuery(query)
        let segments = splitPath(path)

        let isWatchPath = segments.count == 1 && segments[0] == "watch" && !(params["v"] ?? []).isEmpty
        let isShortLink = host == "youtu.be" && !segments.isEmpty

        let raw: String
        if let lists = params["list"], !lists.isEmpty {
            var distinct = Set<String>()
            for list in lists { distinct.insert(list) }
            if distinct.count > 1 {
                return .failure(reason: "ambiguous", message: "This link points at more than one playlist.")
            }
            raw = lists[0]
        } else if segments.count > 1 && segments[0] == "browse" {
            let browseID = segments[1]
            if browseID.hasPrefix("VL") {
                raw = browseID
            } else if browseID.hasPrefix("MPRE") {
                return .failure(reason: "no-playlist", message: "That link is an album, not a playlist.")
            } else if browseID.hasPrefix("UC") {
                return .failure(reason: "no-playlist", message: "That link is an artist, not a playlist.")
            } else {
                return .failure(reason: "no-playlist", message: "That link is not a playlist.")
            }
        } else if isWatchPath || isShortLink {
            let videoID: String
            if segments.count == 1 && segments[0] == "watch", let v = params["v"]?.first {
                videoID = v
            } else {
                videoID = segments.first ?? ""
            }
            guard isValidVideoID(videoID) else {
                return .failure(reason: "bad-id", message: "That does not look like a valid video id.")
            }
            return .track(videoID: videoID)
        } else {
            return .failure(
                reason: "no-playlist",
                message: "That link has no playlist, paste a playlist or a “Share playlist” link."
            )
        }

        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawID = trimmedRaw.hasPrefix("VL") ? String(trimmedRaw.dropFirst(2)) : trimmedRaw
        if rawID.isEmpty || rawID.utf8.count > 256 || !isValidPlaylistID(rawID) {
            return .failure(reason: "bad-id", message: "That does not look like a valid playlist id.")
        }
        let watch = isWatchPath || isShortLink
        return .playlist(id: "VL" + rawID, rawID: rawID, watch: watch)
    }

    // MARK: - Spotify

    private static let spotifyKinds: Set<String> = ["track", "album", "playlist", "artist"]

    static func parseSpotify(_ input: String) -> SpotifyLink {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return .failure(reason: "empty", message: "")
        }
        if text.utf8.count > 4096 {
            return .failure(reason: "invalid", message: "That link is too long.")
        }
        if text.hasPrefix("spotify:") {
            return parseSpotifyURI(text)
        }
        var working = text
        if working.lowercased().hasPrefix("open.spotify.com/") {
            working = "https://" + working
        }
        guard let parts = splitScheme(working) else {
            return .failure(reason: "not-link", message: "")
        }
        let scheme = parts.scheme
        let afterColon = parts.rest
        let lowerScheme = scheme.lowercased()
        guard lowerScheme == "http" || lowerScheme == "https" else {
            return .failure(reason: "scheme", message: "Only Spotify links are supported.")
        }
        guard afterColon.hasPrefix("//") else {
            return .failure(reason: "scheme", message: "Only Spotify links are supported.")
        }
        let rest = String(afterColon.dropFirst(2))
        let cut = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
        let authority: String
        let initialTail: String
        if let cut {
            authority = String(rest[..<cut])
            initialTail = String(rest[cut...])
        } else {
            authority = rest
            initialTail = ""
        }
        if authority.contains("@") {
            return .failure(reason: "invalid", message: "Paste a public share link without login details.")
        }
        var host = authority.lowercased()
        if let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        if host != "open.spotify.com" {
            return .failure(reason: "host", message: "Only Spotify links are supported.")
        }
        var tail = initialTail
        if let hash = tail.firstIndex(of: "#") {
            tail = String(tail[..<hash])
        }
        var path = tail
        if let question = tail.firstIndex(of: "?") {
            path = String(tail[..<question])
        }
        var segments = splitPath(path)
        if let first = segments.first, first.hasPrefix("intl-") {
            segments.removeFirst()
        }
        if let first = segments.first, first == "embed" {
            segments.removeFirst()
        }
        guard segments.count >= 2 else {
            return .failure(reason: "no-item", message: "That link has no track, album, playlist or artist.")
        }
        return spotifyLinkItem(kind: segments[0], id: segments[1])
    }

    private static func parseSpotifyURI(_ text: String) -> SpotifyLink {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else {
            return .failure(reason: "invalid", message: "That does not look like a Spotify link.")
        }
        return spotifyLinkItem(kind: parts[1], id: parts[2])
    }

    private static func spotifyLinkItem(kind: String, id: String) -> SpotifyLink {
        guard spotifyKinds.contains(kind) else {
            return .failure(reason: "no-item", message: "That link is not a track, album, playlist or artist.")
        }
        guard isValidSpotifyID(id) else {
            return .failure(reason: "bad-id", message: "That does not look like a valid Spotify id.")
        }
        return .item(kind: kind, id: "spotify:\(kind):\(id)")
    }

    // MARK: - Shared parsing helpers

    /// Splits a leading `scheme:` (`^[A-Za-z][A-Za-z0-9+.-]*:`). Returns nil
    /// when the text has no valid scheme prefix.
    private static func splitScheme(_ text: String) -> (scheme: String, rest: String)? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let prefix = text[..<colon]
        guard let first = prefix.unicodeScalars.first, isASCIILetter(first) else { return nil }
        for scalar in prefix.unicodeScalars.dropFirst() {
            let value = scalar.value
            guard isASCIILetter(scalar) || isASCIIDigit(scalar)
                || value == 43 || value == 45 || value == 46 else {
                return nil
            }
        }
        return (String(prefix), String(text[text.index(after: colon)...]))
    }

    /// True when the input without a scheme still looks like a YouTube URL
    /// or host rather than plain search text.
    private static func looksLikeYouTubeLink(_ text: String) -> Bool {
        if text.contains(where: { $0.isWhitespace }) { return false }
        if text.contains("/") || text.contains("?") || text.contains("#") { return true }
        var host = text.lowercased()
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard !port.isEmpty, port.unicodeScalars.allSatisfy({ isASCIIDigit($0) }) else { return false }
            host = String(host[..<colon])
        }
        if playlistHosts.contains(host) { return true }
        return host.contains(".") && isValidHost(host)
    }

    private static func parsePlaylistQuery(_ query: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for part in query.split(separator: "&", omittingEmptySubsequences: false) {
            if part.isEmpty { continue }
            let pair = String(part)
            let key: String
            let value: String
            if let equals = pair.firstIndex(of: "=") {
                key = String(pair[..<equals])
                value = String(pair[pair.index(after: equals)...])
            } else {
                key = pair
                value = ""
            }
            out[tolerantQueryUnescape(key), default: []].append(tolerantQueryUnescape(value))
        }
        return out
    }

    private static func tolerantQueryUnescape(_ value: String) -> String {
        let spaced = value.replacingOccurrences(of: "+", with: " ")
        if let decoded = spaced.removingPercentEncoding {
            return decoded
        }
        return spaced
    }

    private static func splitPath(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func leadingDecimal(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first, isASCIIDigit(first) else { return false }
        for scalar in value.unicodeScalars.dropFirst() {
            if scalar.value == 47 || scalar.value == 63 || scalar.value == 35 { return true }
            if !isASCIIDigit(scalar) { return false }
        }
        return true
    }

    private static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func isASCIIDigit(_ scalar: UnicodeScalar) -> Bool {
        scalar.value >= 48 && scalar.value <= 57
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        return host.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return (value >= 97 && value <= 122)
                || isASCIIDigit(scalar) || value == 46 || value == 45
        }
    }

    private static func isValidPlaylistID(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return isASCIILetter(scalar) || isASCIIDigit(scalar) || value == 95 || value == 45
        }
    }

    private static func isValidVideoID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return isASCIILetter(scalar) || isASCIIDigit(scalar) || value == 95 || value == 45
        }
    }

    private static func isValidSpotifyID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            isASCIILetter(scalar) || isASCIIDigit(scalar)
        }
    }
}
