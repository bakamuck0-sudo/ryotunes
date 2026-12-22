import Foundation

// MARK: - IDs

/// Internet-radio id helpers.
///
/// Track and browse ids are `RYOTUNES_RADIO:<uuid>` where `<uuid>` is the
/// Radio Browser `stationuuid` (8-4-4-4-12 hex, case-insensitive). Mirrors the
/// `ID` / `UUIDFromID` helpers in Go `internal/provider/radio/radio.go`, with
/// the stricter UUID shape required by the iOS pass-5 contract.
enum RadioID {
    static let prefix = "RYOTUNES_RADIO:"

    /// Builds the internet-radio id for a station UUID.
    static func id(uuid: String) -> String {
        prefix + uuid
    }

    /// Extracts and validates the UUID from a `RYOTUNES_RADIO:<uuid>` id.
    /// Returns `nil` for a missing prefix or a malformed UUID.
    static func uuid(fromID id: String) -> String? {
        guard id.hasPrefix(prefix) else { return nil }
        let uuid = String(id.dropFirst(prefix.count))
        return isValidUUID(uuid) ? uuid : nil
    }

    /// True for an 8-4-4-4-12 hex UUID (case-insensitive).
    static func isValidUUID(_ raw: String) -> Bool {
        let scalars = Array(raw.unicodeScalars)
        guard scalars.count == 36 else { return false }
        for (index, scalar) in scalars.enumerated() {
            switch index {
            case 8, 13, 18, 23:
                guard scalar.value == 45 else { return false } // "-"
            default:
                let value = scalar.value
                let isDigit = value >= 48 && value <= 57 // 0-9
                let isUpper = value >= 65 && value <= 70 // A-F
                let isLower = value >= 97 && value <= 102 // a-f
                guard isDigit || isUpper || isLower else { return false }
            }
        }
        return true
    }
}

// MARK: - Text and URL normalization

/// Normalization helpers shared by station decoding (mirrors Go `cleanText`
/// and `safeHTTPURL` in `internal/provider/radio/radio.go`).
enum RadioText {
    /// Trims whitespace, drops control characters and caps the result at
    /// `maximum` characters. Never returns leading/trailing whitespace.
    static func clean(_ raw: String?, max maximum: Int) -> String {
        guard maximum > 0, let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let controls = CharacterSet.controlCharacters
        var out = ""
        out.reserveCapacity(min(trimmed.count, maximum))
        for character in trimmed {
            if character.unicodeScalars.contains(where: { controls.contains($0) }) {
                continue
            }
            out.append(character)
            if out.count >= maximum { break }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the trimmed string when it is an absolute `http`/`https` URL
    /// with a host; `nil` otherwise (empty, other schemes, malformed).
    static func httpURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4096 else { return nil }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// True when `url` is an absolute `https` URL (case-insensitive scheme).
    static func isHTTPS(_ url: String) -> Bool {
        URLComponents(string: url)?.scheme?.lowercased() == "https"
    }
}

// MARK: - Station

/// Normalized Radio Browser station (contract type, ios/ARCHITECTURE.md pass 5).
struct RadioStation: Codable, Equatable, Sendable {
    let uuid: String            // stationuuid
    let name: String
    let url: String             // url_resolved (preferred) or url, http(s)
    let favicon: String?
    let codec: String?
    let bitrate: Int
    let country: String?
    let tags: String?
    let votes: Int?
}

extension RadioStation {

    /// Track mapping for the one-item live-radio queue shape:
    /// id `RYOTUNES_RADIO:<uuid>`, title = name, artists `["Live Radio"]`,
    /// album `"Internet Radio"`, favicon thumbnail, source `.radio`, 0 s.
    func toTrack() -> Track {
        Track(
            id: RadioID.id(uuid: uuid),
            title: name,
            artists: ["Live Radio"],
            album: "Internet Radio",
            duration: 0,
            thumbnailURL: thumbnailString,
            source: .radio
        )
    }

    /// Browse row for the Radio directory.
    func toBrowseItem() -> BrowseItem {
        BrowseItem(
            id: RadioID.id(uuid: uuid),
            kind: .station,
            title: name,
            subtitle: subtitle,
            thumbnailURL: thumbnailURL,
            provider: .radio
        )
    }

    /// Trimmed favicon string, or `nil` when absent/empty.
    var thumbnailString: String? {
        guard let favicon else { return nil }
        let trimmed = favicon.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Favicon URL for browse rows.
    var thumbnailURL: URL? {
        guard let thumbnailString else { return nil }
        return URL(string: thumbnailString)
    }

    /// Short subtitle: `[country, first tag, codec/bitrate].compact()` joined
    /// with a middle dot, e.g. `"Canada · indie · AAC 192 kbps"`.
    var subtitle: String? {
        var parts: [String] = []
        if let country, !country.isEmpty {
            parts.append(country)
        }
        if let tag = firstTag {
            parts.append(tag)
        }
        if let quality = qualityLabel {
            parts.append(quality)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// First non-empty tag from the comma-separated `tags` field, capped so
    /// the subtitle stays short.
    private var firstTag: String? {
        guard let tags else { return nil }
        for raw in tags.split(separator: ",") {
            let tag = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty {
                return String(tag.prefix(24))
            }
        }
        return nil
    }

    /// `"AAC 192 kbps"`, `"AAC"`, `"192 kbps"`, or `nil`.
    private var qualityLabel: String? {
        let codecValue = codec?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bitrateValue = bitrate > 0 ? "\(bitrate) kbps" : ""
        switch (codecValue.isEmpty, bitrateValue.isEmpty) {
        case (false, false):
            return "\(codecValue) \(bitrateValue)"
        case (false, true):
            return codecValue
        case (true, false):
            return bitrateValue
        case (true, true):
            return nil
        }
    }
}

// MARK: - Wire row

/// Tolerant wire row from Radio Browser (`/json/stations/...`).
///
/// Every field is optional and decoded independently so one odd row (wrong
/// type, missing `bitrate`/`votes`, null text) never fails the whole array.
/// `bitrate`/`votes` also accept numeric strings and integral doubles.
struct RadioStationJSON: Decodable, Sendable {
    let stationuuid: String?
    let name: String?
    let url_resolved: String?
    let url: String?
    let favicon: String?
    let codec: String?
    let bitrate: Int?
    let country: String?
    let tags: String?
    let votes: Int?

    private enum CodingKeys: String, CodingKey {
        case stationuuid, name, url_resolved, url, favicon, codec, bitrate, country, tags, votes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stationuuid = Self.decodeString(container, .stationuuid)
        name = Self.decodeString(container, .name)
        url_resolved = Self.decodeString(container, .url_resolved)
        url = Self.decodeString(container, .url)
        favicon = Self.decodeString(container, .favicon)
        codec = Self.decodeString(container, .codec)
        bitrate = Self.decodeInt(container, .bitrate)
        country = Self.decodeString(container, .country)
        tags = Self.decodeString(container, .tags)
        votes = Self.decodeInt(container, .votes)
    }

    private static func decodeString(
        _ container: KeyedDecodingContainer<CodingKeys>,
        _ key: CodingKeys
    ) -> String? {
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            return value
        }
        return nil
    }

    private static func decodeInt(
        _ container: KeyedDecodingContainer<CodingKeys>,
        _ key: CodingKeys
    ) -> Int? {
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key),
           let exact = Int(exactly: value) {
            return exact
        }
        if let raw = try? container.decodeIfPresent(String.self, forKey: key),
           let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return value
        }
        return nil
    }

    /// Normalizes the row per the Go reference (`normalizeStation`):
    /// - requires a valid 8-4-4-4-12 hex UUID (lowercased for canonical ids),
    ///   a non-empty name and an http(s) stream URL. Among `url_resolved` and
    ///   `url` an https candidate is preferred; the first valid http
    ///   candidate is the fallback;
    /// - trims text fields, drops control characters, uppercases `codec`,
    ///   clamps `bitrate` to `>= 0`;
    /// - drops a non-http(s) favicon; empty optional text becomes `nil`.
    func normalized() -> RadioStation? {
        let uuid = (stationuuid ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard RadioID.isValidUUID(uuid) else { return nil }

        let cleanedName = RadioText.clean(name, max: 200)
        guard !cleanedName.isEmpty else { return nil }

        let candidates = [url_resolved, url].compactMap { RadioText.httpURL($0) }
        let streamURL = candidates.first(where: RadioText.isHTTPS) ?? candidates.first
        guard let streamURL else {
            return nil
        }

        let cleanedCodec = RadioText.clean(codec, max: 32).uppercased()
        let cleanedCountry = RadioText.clean(country, max: 100)
        let cleanedTags = RadioText.clean(tags, max: 512)

        return RadioStation(
            uuid: uuid,
            name: cleanedName,
            url: streamURL,
            favicon: RadioText.httpURL(favicon),
            codec: cleanedCodec.isEmpty ? nil : cleanedCodec,
            bitrate: max(0, bitrate ?? 0),
            country: cleanedCountry.isEmpty ? nil : cleanedCountry,
            tags: cleanedTags.isEmpty ? nil : cleanedTags,
            votes: votes
        )
    }
}
