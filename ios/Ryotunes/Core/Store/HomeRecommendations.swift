import Foundation

/// "Picked for you" ranking for the Home screen (pass 8).
///
/// Pure, deterministic port of Go `internal/client/state/recommendations.go`
/// (`PickedForYou`) over the signals available on iOS: local play counts
/// (`topArtists`) and the recent-play list. There is no picks store, so the
/// pick term is 0; `ArtistPlayCount` carries no last-played timestamp, so the
/// recency term is 0 and `recentTracks` only drives fatigue.
enum PickedForYou {

    static let maxItems = 12

    private static let poolMax = 300
    private static let rankDecay = 0.06
    private static let weightRank = 0.45
    private static let weightArtist = 0.40
    private static let weightRecency = 0.20
    private static let weightPick = 0.15
    private static let weightFatigue = 0.70
    private static let weightMissingArt = 0.30
    private static let mmrLambda = 0.72

    private struct Candidate {
        let item: BrowseItem
        let rank: Int
        let relevance: Double
        let artist: String
        let kind: String
        var maxSimilarity: Double
        var selected: Bool
    }

    /// Ranks `items` using local listening signals, returning at most
    /// `maxItems` items. Deterministic for the same inputs.
    static func rank(
        items: [BrowseItem],
        recentTracks: [Track],
        topArtists: [ArtistPlayCount],
        now: Date = Date()
    ) -> [BrowseItem] {
        // Go keys artist affinity by provider-qualified artist id and by
        // lowercased first-artist name. iOS only has names, so match names.
        var playsByName: [String: Int] = [:]
        var maxCount = 0
        for artist in topArtists where artist.plays > 0 {
            if artist.plays > maxCount { maxCount = artist.plays }
            let name = firstArtist(artist.name)
            guard !name.isEmpty else { continue }
            if let prior = playsByName[name] {
                if artist.plays > prior { playsByName[name] = artist.plays }
            } else {
                playsByName[name] = artist.plays
            }
        }

        let recentIDs = Set(recentTracks.map(\.id).filter { !$0.isEmpty })

        var pool: [Candidate] = []
        pool.reserveCapacity(min(Self.poolMax, items.count))
        var seen = Set<String>()

        for item in items {
            if pool.count >= Self.poolMax { break }
            guard usable(item) else { continue }
            guard seen.insert(item.id).inserted else { continue }

            let rank = pool.count
            let subtitleArtist = firstArtist(item.subtitle ?? "")
            let matchedPlays = subtitleArtist.isEmpty ? nil : playsByName[subtitleArtist]

            let prior = 1.0 / (1.0 + Self.rankDecay * Double(rank))
            var affinity = 0.0
            var artist: String
            if let plays = matchedPlays, maxCount > 0 {
                affinity = clamp01(Double(plays) / Double(maxCount))
                artist = subtitleArtist
            } else if item.kind == .artist {
                artist = item.id.lowercased()
            } else {
                artist = subtitleArtist
            }

            // No LastPlayedAt on ArtistPlayCount: recency is 0. No picks
            // store: pick is 0. Recent tracks only drive fatigue, and without
            // a play timestamp a recent id sits at elapsed 0 (full fatigue).
            let recency = 0.0
            let pick = 0.0
            let fatigue = recentIDs.contains(item.id)
                ? decaySignal(elapsedMS: 0, halfLifeMS: Self.fatigueHalfLifeMS)
                : 0.0
            let missingArt: Double
            if let url = item.thumbnailURL, !url.absoluteString.isEmpty {
                missingArt = 0.0
            } else {
                missingArt = 1.0
            }

            let relevance = Self.weightRank * prior
                + Self.weightArtist * affinity
                + Self.weightRecency * recency
                + Self.weightPick * pick
                - Self.weightFatigue * fatigue
                - Self.weightMissingArt * missingArt

            pool.append(Candidate(
                item: item,
                rank: rank,
                relevance: relevance,
                artist: artist,
                kind: item.kind.rawValue,
                maxSimilarity: 0,
                selected: false
            ))
        }

        var chosen: [Candidate] = []
        chosen.reserveCapacity(min(Self.maxItems, pool.count))
        while chosen.count < Self.maxItems && chosen.count < pool.count {
            let previous = chosen.last
            var best = -1
            var bestScore = 0.0
            for index in pool.indices where !pool[index].selected {
                if let previous {
                    let similarityScore = similarity(pool[index], previous)
                    let updatedMax = max(pool[index].maxSimilarity, similarityScore)
                    pool[index].maxSimilarity = updatedMax
                }
                let score = Self.mmrLambda * pool[index].relevance
                    - (1 - Self.mmrLambda) * pool[index].maxSimilarity
                if best < 0 || score > bestScore
                    || (score == bestScore && before(pool[index], pool[best])) {
                    best = index
                    bestScore = score
                }
            }
            if best < 0 { break }
            pool[best].selected = true
            chosen.append(pool[best])
        }
        return chosen.map(\.item)
    }

    // MARK: - Helpers

    private static let fatigueHalfLifeMS: Double = 3 * 86_400 * 1000

    /// Port of Go `usableRecommendation`.
    private static func usable(_ item: BrowseItem) -> Bool {
        guard !item.id.isEmpty else { return false }
        guard !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch item.kind {
        case .song, .album, .playlist, .artist:
            return true
        case .station:
            return false
        }
    }

    /// Port of Go `state.FirstArtist`: the leading artist before the usual
    /// credit separators, lowercased for case-insensitive matching.
    private static func firstArtist(_ artists: String) -> String {
        let lower = artists.lowercased()
        let separators = [",", "&", "•", " feat. ", " feat ", " ft. ", " ft "]
        var cut = lower.endIndex
        for separator in separators {
            if let range = lower.range(of: separator), range.lowerBound < cut {
                cut = range.lowerBound
            }
        }
        return lower[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func similarity(_ lhs: Candidate, _ rhs: Candidate) -> Double {
        if !lhs.artist.isEmpty && lhs.artist == rhs.artist { return 1 }
        if !lhs.kind.isEmpty && lhs.kind == rhs.kind { return 0.28 }
        return 0
    }

    private static func before(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.relevance != rhs.relevance { return lhs.relevance > rhs.relevance }
        if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
        return lhs.item.id < rhs.item.id
    }

    private static func decaySignal(elapsedMS: Double, halfLifeMS: Double) -> Double {
        if elapsedMS <= 0 { return 1 }
        return clamp01(pow(2, -elapsedMS / halfLifeMS))
    }

    private static func clamp01(_ value: Double) -> Double {
        max(0, min(1, value))
    }
}
