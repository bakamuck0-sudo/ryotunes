import Foundation

/// Resolves a `ShareCardModel` from a track, playback position, lyrics and
/// recent play count, mirroring the Go share dialog
/// (`internal/client/ui/widgets/share.go` + `look/card.go`).
enum ShareCardBuilder {

    /// Builds the model for a card. `serial` is a fresh random number in
    /// `1...9999` when nil.
    static func build(
        track: Track,
        position: Double,
        style: ShareCardStyle,
        format: ShareCardFormat,
        lyrics: Lyrics?,
        plays30d: Int,
        serial: Int? = nil
    ) -> ShareCardModel {
        let credit = splitFeature(title: track.title, artists: track.artists.joined(separator: ", "))
        let title = credit.title.isEmpty ? "Unknown title" : credit.title
        let artists = credit.artists.isEmpty ? "Unknown artist" : credit.artists

        let trimmedAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = trimmedAlbum.isEmpty ? nil : trimmedAlbum

        let duration = track.duration
        let upperBound = max(duration, 0)
        let clampedPosition = min(max(position, 0), upperBound)

        let thumbnail = track.thumbnailURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artworkURL = thumbnail.isEmpty ? nil : URL(string: thumbnail)

        let lyric = selectLyrics(lyrics: lyrics, position: clampedPosition)

        return ShareCardModel(
            title: title,
            artists: artists,
            album: album,
            duration: duration,
            position: clampedPosition,
            style: style,
            format: format,
            serial: serial ?? Int.random(in: 1...9999),
            rarity: ShareCardRarity.forPlays(plays30d),
            lyricLine: lyric.current,
            lyricNextLine: lyric.next,
            artworkURL: artworkURL,
            brandName: "Ryotunes",
            site: "ryoku.dev"
        )
    }

    // MARK: - Featured credit

    private static let featuredBracketPattern = try? NSRegularExpression(
        pattern: #"(?i)[(\[]\s*(?:feat\.?|ft\.?|featuring)\s+([^)\]]+?)\s*[)\]]"#
    )
    private static let featuredBarePattern = try? NSRegularExpression(
        pattern: #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#
    )

    /// Splits a featured credit out of the title and appends it to the
    /// artists list, avoiding a duplicate credit (Go `splitFeature`).
    private static func splitFeature(title: String, artists: String) -> (title: String, artists: String) {
        var trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var trimmedArtists = artists.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let match = firstMatch(in: trimmedTitle, patterns: [featuredBracketPattern, featuredBarePattern]),
              let guestRange = Range(match.range(at: 1), in: trimmedTitle),
              let fullRange = Range(match.range, in: trimmedTitle) else {
            return (trimmedTitle, trimmedArtists)
        }
        let guest = String(trimmedTitle[guestRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        trimmedTitle = trimmedTitle.replacingCharacters(in: fullRange, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !guest.isEmpty else { return (trimmedTitle, trimmedArtists) }

        if trimmedArtists.isEmpty {
            trimmedArtists = guest
        } else if !trimmedArtists.lowercased().contains(guest.lowercased()) {
            trimmedArtists += ", " + guest
        }
        return (trimmedTitle, trimmedArtists)
    }

    private static func firstMatch(in text: String, patterns: [NSRegularExpression?]) -> NSTextCheckingResult? {
        let range = NSRange(text.startIndex..., in: text)
        for pattern in patterns {
            guard let pattern else { continue }
            if let match = pattern.firstMatch(in: text, options: [], range: range) {
                return match
            }
        }
        return nil
    }

    // MARK: - Lyrics

    /// Current and next lyric line for a synced document at `position`
    /// seconds. Plain, unsynced or absent lyrics yield nil for both.
    private static func selectLyrics(
        lyrics: Lyrics?,
        position: Double
    ) -> (current: String?, next: String?) {
        guard let lyrics, lyrics.synced, !lyrics.lines.isEmpty else { return (nil, nil) }
        let positionMS = position * 1000

        var firstTimedIndex: Int?
        var lastAtOrBefore: Int?
        for (index, line) in lyrics.lines.enumerated() {
            guard let timeMS = line.timeMS else { continue }
            guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if firstTimedIndex == nil { firstTimedIndex = index }
            if Double(timeMS) <= positionMS {
                lastAtOrBefore = index
            }
        }
        guard let currentIndex = lastAtOrBefore ?? firstTimedIndex else { return (nil, nil) }

        let current = lyrics.lines[currentIndex].text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var next: String?
        if currentIndex + 1 < lyrics.lines.count {
            for line in lyrics.lines[(currentIndex + 1)...] {
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    next = text
                    break
                }
            }
        }
        return (current, next)
    }
}
