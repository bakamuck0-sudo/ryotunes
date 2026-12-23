import Foundation
import GRDB

/// Resolves lyrics for a track: local companion files beside the audio,
/// the GRDB `lyrics_cache` (positive hits and 24 h negative misses), then
/// remote providers — LRCLIB (exact, then fuzzy search) and lrc.red (ISRC
/// search → word-timed TTML, falling back to LRC).
///
/// Mirrors Go `internal/lyrics/{service,providers,lrcred,local}.go`. The
/// method is non-throwing by contract: every failure (network, decode,
/// cancellation) resolves to `nil` and is never cached as a negative result.
actor LyricsService {

    // MARK: - Constants

    static let userAgent = "Ryotunes/1.0.0 (iOS)"
    static let cacheKeyPrefix = "m2:"
    static let missTTL: TimeInterval = 24 * 60 * 60
    static let tier1Budget: TimeInterval = 4
    static let tier2Budget: TimeInterval = 5
    static let youtubeBudget: TimeInterval = 5
    /// Overall budget for a cold fetch (tier 1 + tier 2 plus request overhead).
    static let fetchBudget: TimeInterval = 12
    static let lrclibRoot = URL(string: "https://lrclib.net/api")!
    static let lrcRedRoot = URL(string: "https://lrc.red")!
    static let lrcRedMinSimilarity = 0.72
    static let lrcRedLengthSlack: Double = 4
    static let lrcRedMaxCandidates = 2
    static let defaultRetryDelay: TimeInterval = 60
    static let companionLimit = 512 * 1024

    // MARK: - State

    private let db: AppDatabase
    private let session: URLSession
    private let now: @Sendable () -> Date
    private let musicRoot: URL
    private let settings: SettingsStore?
    private let youtubeLyrics: (@Sendable (Track) async -> Lyrics?)?
    private var lrclibRetryAt: Date?
    private var lrcRedRetryAt: Date?

    init(
        db: AppDatabase,
        session: URLSession = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        musicRoot: URL = LocalPaths.musicRoot,
        settings: SettingsStore? = nil,
        youtubeLyrics: (@Sendable (Track) async -> Lyrics?)? = nil
    ) {
        self.db = db
        self.session = session
        self.now = now
        self.musicRoot = musicRoot
        self.settings = settings
        self.youtubeLyrics = youtubeLyrics
    }

    // MARK: - Public API

    /// Resolves lyrics for `track`, or `nil` when none are available.
    func lyrics(for track: Track) async -> Lyrics? {
        guard !track.id.isEmpty, track.source != .radio else { return nil }

        // 1. Local companion files beside the audio.
        if track.source == .local, let local = localLyrics(for: track) {
            return output(local)
        }

        // 2. Cache: positive rows never expire, negative rows expire after 24 h.
        let key = Self.cacheKeyPrefix + track.id
        switch readCache(key: key) {
        case .hit(let lyrics):
            return output(Self.clearingRomanization(lyrics))
        case .miss:
            return nil
        case .none:
            break
        }

        if Task.isCancelled { return nil }

        let query = LyricsMatcher.makeQuery(
            title: track.title,
            artists: track.artists,
            album: track.album,
            duration: track.duration
        )
        guard !query.title.isEmpty else { return nil }

        let resolution = await resolveRemote(query: query, track: track)
        if Task.isCancelled { return nil }

        switch resolution {
        case .found(let lyrics):
            // Cache the raw source document; romanization is output-only.
            let raw = Self.clearingRomanization(lyrics)
            writeCache(key: key, lyrics: raw)
            return output(raw)
        case .notFound:
            writeCache(key: key, lyrics: nil)
            return nil
        case .uncertain:
            return nil
        }
    }

    /// Applies the output-only romanization setting to a resolved document.
    private func output(_ lyrics: Lyrics?) -> Lyrics? {
        guard let lyrics else { return nil }
        guard settings?.bool("lyrics_romanize") == true else { return lyrics }
        return LyricsRomanizer.apply(to: lyrics)
    }

    /// Removes any previously attached readings so cached documents stay raw.
    private static func clearingRomanization(_ lyrics: Lyrics) -> Lyrics {
        guard lyrics.lines.contains(where: { $0.romanized != nil }) else { return lyrics }
        let lines = lyrics.lines.map { line in
            LyricsLine(
                timeMS: line.timeMS,
                endTimeMS: line.endTimeMS,
                text: line.text,
                words: line.words,
                romanized: nil
            )
        }
        return Lyrics(
            source: lyrics.source,
            synced: lyrics.synced,
            instrumental: lyrics.instrumental,
            lines: lines
        )
    }

    // MARK: - Local files

    private func localLyrics(for track: Track) -> Lyrics? {
        let relative: String?
        if let localPath = track.localPath, !localPath.isEmpty {
            relative = localPath
        } else {
            relative = Track.relativePath(fromLocalID: track.id)
        }
        guard let relative,
              let audioURL = LocalPaths.resolve(relativePath: relative, under: musicRoot) else {
            return nil
        }
        let base = audioURL.deletingPathExtension()

        if let text = Self.readCompanion(base.appendingPathExtension("lrc")) {
            let timed = LyricsParser.parseLRC(text, source: "Local file")
            if !timed.lines.isEmpty { return timed }
            let plain = LyricsParser.parsePlain(text, source: "Local file")
            if !plain.lines.isEmpty { return plain }
        }
        if let text = Self.readCompanion(base.appendingPathExtension("txt")) {
            let plain = LyricsParser.parsePlain(text, source: "Local file")
            if !plain.lines.isEmpty { return plain }
        }
        return nil
    }

    private static func readCompanion(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize,
              size <= companionLimit else {
            return nil
        }
        guard let data = try? Data(contentsOf: url), data.count <= companionLimit else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Cache

    /// Empties the `lyrics_cache` table. Nonisolated and synchronous so it can
    /// be called from `AppEnvironment` on the main actor.
    nonisolated func clearCache() {
        try? db.dbQueue.write { database in
            try database.execute(sql: "DELETE FROM lyrics_cache")
        }
    }

    private enum CacheLookup {
        case hit(Lyrics)
        case miss
        case none
    }

    private func readCache(key: String) -> CacheLookup {
        do {
            let row = try db.dbQueue.read { database in
                try Row.fetchOne(
                    database,
                    sql: "SELECT lyrics_json, fetched_at FROM lyrics_cache WHERE track_id = ?",
                    arguments: [key]
                )
            }
            guard let row else { return .none }
            let json: String? = row["lyrics_json"]
            let fetchedAt: Int64 = row["fetched_at"]
            if let json {
                guard let data = json.data(using: .utf8),
                      let lyrics = try? JSONDecoder().decode(Lyrics.self, from: data) else {
                    return .none
                }
                return .hit(lyrics)
            }
            let age = now().timeIntervalSince1970 - Double(fetchedAt)
            return age < Self.missTTL ? .miss : .none
        } catch {
            return .none
        }
    }

    private func writeCache(key: String, lyrics: Lyrics?) {
        let fetchedAt = Int64(now().timeIntervalSince1970)
        let json: String?
        if let lyrics {
            guard let data = try? JSONEncoder().encode(lyrics) else { return }
            json = String(data: data, encoding: .utf8)
        } else {
            json = nil
        }
        do {
            try db.dbQueue.write { database in
                try database.execute(
                    sql: "INSERT OR REPLACE INTO lyrics_cache (track_id, lyrics_json, fetched_at) VALUES (?, ?, ?)",
                    arguments: [key, json, fetchedAt]
                )
            }
        } catch {
            // Cache writes are best effort.
        }
    }

    // MARK: - Remote resolution

    private enum ProviderOutcome: Sendable {
        case lyrics(Lyrics)
        case empty
        case failed
    }

    private enum RemoteResolution {
        case found(Lyrics)
        case notFound
        case uncertain
    }

    private struct Tier1Outcome: Sendable {
        var timed: Lyrics?
        var plain: Lyrics?
        var anyFailed = false
        var timedOut = false
    }

    private enum RaceEvent: Sendable {
        case lrclib(ProviderOutcome)
        case lrcRed(ProviderOutcome)
        case timeout
        case ignored
    }

    private enum Host: Sendable {
        case lrclib
        case lrcRed
    }

    private struct LRCLIBTrack: Decodable, Sendable {
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
        let duration: Double?
        let trackName: String?
        let artistName: String?
    }

    private struct LRCRedHit: Decodable, Sendable {
        let isrc: String?
        let title: String?
        let artist: String?
        let album: String?
        let duration: Double?
        let byModel: Bool?
    }

    private struct LRCRedSearchResponse: Decodable, Sendable {
        let hits: [LRCRedHit]?
    }

    private enum LRCSearchResult {
        case hits([LRCRedHit])
        case failed
    }

    private enum LRCFetchResult {
        case lyrics(Lyrics)
        case none
        case failed
    }

    private enum YouTubeEvent: Sendable {
        case lyrics(Lyrics?)
        case timeout
        case ignored
    }

    private func resolveRemote(query: LyricsQuery, track: Track) async -> RemoteResolution {
        let tier1 = await raceTier1(query: query)
        if let timed = tier1.timed { return .found(timed) }

        var youtubePlain: Lyrics?
        if track.source == .youtube, let youtubeLyrics = self.youtubeLyrics {
            let fetched = await youtubeWithinBudget(track: track, closure: youtubeLyrics)
            if let raw = fetched, !raw.isEmpty {
                let lyrics = query.variant ? LyricsMatcher.stripTiming(raw) : raw
                if lyrics.synced || lyrics.instrumental {
                    return .found(lyrics)
                }
                youtubePlain = lyrics
            }
        }

        guard !Task.isCancelled else { return .uncertain }
        var lrclibPlain: Lyrics?
        let tier2 = await lrclibSearch(query: query)
        switch tier2 {
        case .lyrics(let lyrics):
            if lyrics.synced || lyrics.instrumental {
                return .found(lyrics)
            }
            lrclibPlain = lyrics
        case .empty, .failed:
            break
        }

        // Plain fallback order: tier-1 plain, YouTube plain, then LRCLIB search.
        if let plain = tier1.plain ?? youtubePlain ?? lrclibPlain {
            return .found(plain)
        }
        switch tier2 {
        case .lyrics(_):
            return .uncertain
        case .empty:
            if !tier1.anyFailed && !tier1.timedOut {
                return .notFound
            }
            return .uncertain
        case .failed:
            return .uncertain
        }
    }

    /// Runs the YouTube Music lyric source with a short budget. A slow closure
    /// is cancelled; any error or timeout resolves to `nil`.
    private func youtubeWithinBudget(
        track: Track,
        closure: @escaping @Sendable (Track) async -> Lyrics?
    ) async -> Lyrics? {
        await withTaskGroup(of: YouTubeEvent.self) { group in
            group.addTask {
                .lyrics(await closure(track))
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(Self.youtubeBudget * 1_000_000_000))
                    return .timeout
                } catch {
                    return .ignored
                }
            }
            var result: Lyrics?
            var done = false
            while let event = await group.next() {
                switch event {
                case .ignored:
                    continue
                case .lyrics(let lyrics):
                    if !done {
                        result = lyrics
                        done = true
                    }
                    group.cancelAll()
                case .timeout:
                    if !done {
                        result = nil
                        done = true
                    }
                    group.cancelAll()
                }
                if done { break }
            }
            return result
        }
    }

    /// Races LRCLIB exact and lrc.red with a shared 4 s budget. The first
    /// synced or instrumental result wins and cancels its peers; plain results
    /// are kept as a fallback.
    private func raceTier1(query: LyricsQuery) async -> Tier1Outcome {
        var outcome = Tier1Outcome()
        await withTaskGroup(of: RaceEvent.self) { group in
            group.addTask {
                let result = await self.lrclibExact(query: query)
                return .lrclib(result)
            }
            group.addTask {
                let result = await self.lrcRed(query: query)
                return .lrcRed(result)
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(Self.tier1Budget * 1_000_000_000))
                    return .timeout
                } catch {
                    return .ignored
                }
            }

            var remaining = 2
            while let event = await group.next() {
                switch event {
                case .ignored:
                    continue
                case .timeout:
                    outcome.timedOut = true
                    group.cancelAll()
                    remaining = 0
                case .lrclib(let result), .lrcRed(let result):
                    remaining -= 1
                    switch result {
                    case .lyrics(let lyrics):
                        if lyrics.synced || lyrics.instrumental {
                            outcome.timed = lyrics
                            group.cancelAll()
                            remaining = 0
                            break
                        }
                        if outcome.plain == nil {
                            outcome.plain = lyrics
                        }
                    case .empty:
                        break
                    case .failed:
                        outcome.anyFailed = true
                    }
                    if remaining <= 0 {
                        group.cancelAll()
                    }
                }
                if remaining <= 0 { break }
            }
        }
        return outcome
    }

    // MARK: - LRCLIB

    private func lrclibExact(query: LyricsQuery) async -> ProviderOutcome {
        if isCooling(.lrclib) { return .failed }
        var items: [URLQueryItem] = []
        if !query.title.isEmpty {
            items.append(URLQueryItem(name: "track_name", value: query.title))
        }
        if !query.artists.isEmpty {
            items.append(URLQueryItem(name: "artist_name", value: query.artists))
        }
        if let album = query.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        // A tempo variant leaves the length out so LRCLIB answers with the
        // original recording, which is then retimed.
        if let duration = query.duration, !query.variant {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        guard let url = Self.url(base: Self.lrclibRoot.appendingPathComponent("get"), items: items) else {
            return .failed
        }
        let request = makeRequest(url: url, accept: nil, timeout: Self.tier1Budget)
        switch await httpGet(request) {
        case .failure:
            return .failed
        case .success(let response):
            if response.status == 429 {
                applyBackoff(.lrclib, retryAfter: response.header("Retry-After"))
                return .failed
            }
            if response.status == 404 { return .empty }
            guard response.status == 200 else { return .failed }
            guard let track = try? JSONDecoder().decode(LRCLIBTrack.self, from: response.body) else {
                return .failed
            }
            guard let lyrics = lrclibLyrics(from: track) else { return .empty }
            return .lyrics(applyVariantTiming(lyrics, query: query, candidateDuration: track.duration))
        }
    }

    private func lrclibSearch(query: LyricsQuery) async -> ProviderOutcome {
        if isCooling(.lrclib) { return .failed }
        var items: [URLQueryItem] = []
        if !query.title.isEmpty {
            items.append(URLQueryItem(name: "track_name", value: query.title))
        }
        if !query.artists.isEmpty {
            items.append(URLQueryItem(name: "artist_name", value: query.artists))
        }
        guard let url = Self.url(base: Self.lrclibRoot.appendingPathComponent("search"), items: items) else {
            return .failed
        }
        let request = makeRequest(url: url, accept: nil, timeout: Self.tier2Budget)
        switch await httpGet(request) {
        case .failure:
            return .failed
        case .success(let response):
            if response.status == 429 {
                applyBackoff(.lrclib, retryAfter: response.header("Retry-After"))
                return .failed
            }
            if response.status == 404 { return .empty }
            guard response.status == 200 else { return .failed }
            guard let tracks = try? JSONDecoder().decode([LRCLIBTrack].self, from: response.body) else {
                return .failed
            }
            let synced = tracks.filter {
                !($0.syncedLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let plain = tracks.filter {
                ($0.syncedLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            for group in [synced, plain] {
                let candidates = group.map {
                    LyricsCandidate(
                        title: $0.trackName ?? "",
                        artists: $0.artistName ?? "",
                        duration: $0.duration
                    )
                }
                guard let picked = LyricsMatcher.pick(query: query, candidates: candidates) else { continue }
                guard let raw = lrclibLyrics(from: group[picked.index]) else { return .empty }
                return .lyrics(picked.timing.apply(to: raw))
            }
            return .empty
        }
    }

    private func lrclibLyrics(from track: LRCLIBTrack) -> Lyrics? {
        if track.instrumental == true {
            return LyricsParser.instrumental(source: "LRCLIB")
        }
        if let synced = track.syncedLyrics,
           !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lyrics = LyricsParser.parseLRC(synced, source: "LRCLIB")
            if !lyrics.lines.isEmpty { return lyrics }
        }
        if let plain = track.plainLyrics {
            let lyrics = LyricsParser.parsePlain(plain, source: "LRCLIB")
            if !lyrics.lines.isEmpty { return lyrics }
        }
        return nil
    }

    private func applyVariantTiming(_ lyrics: Lyrics, query: LyricsQuery, candidateDuration: Double?) -> Lyrics {
        guard query.variant else { return lyrics }
        if let ours = query.duration, let theirs = candidateDuration, theirs > 0, ours > 0 {
            if abs(ours - theirs) <= LyricsMatcher.durationTolerance {
                return lyrics
            }
            return LyricsMatcher.retime(lyrics, ratio: ours / theirs)
        }
        return LyricsMatcher.stripTiming(lyrics)
    }

    // MARK: - lrc.red

    private func lrcRed(query: LyricsQuery) async -> ProviderOutcome {
        if isCooling(.lrcRed) { return .failed }
        let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .empty }
        let primaryArtist = LyricsMatcher.firstArtist(query.artists)
        let primaryQuery = (title + " " + primaryArtist).trimmingCharacters(in: .whitespacesAndNewlines)

        var candidates: [LRCRedHit]
        let firstSearch = await lrcRedSearch(term: primaryQuery, query: query)
        switch firstSearch {
        case .failed:
            return .failed
        case .hits(let hits):
            candidates = hits
        }
        if candidates.isEmpty && !primaryArtist.isEmpty && primaryQuery != title {
            let secondSearch = await lrcRedSearch(term: title, query: query)
            switch secondSearch {
            case .failed:
                return .failed
            case .hits(let hits):
                candidates = hits
            }
        }
        guard !candidates.isEmpty else { return .empty }

        for hit in candidates.prefix(Self.lrcRedMaxCandidates) {
            let fetched = await lrcRedFetch(hit: hit, query: query)
            switch fetched {
            case .lyrics(let lyrics):
                return .lyrics(lyrics)
            case .failed:
                return .failed
            case .none:
                continue
            }
        }
        return .empty
    }

    private func lrcRedSearch(term: String, query: LyricsQuery) async -> LRCSearchResult {
        guard let url = Self.url(
            base: Self.lrcRedRoot.appendingPathComponent("search.json"),
            items: [URLQueryItem(name: "q", value: term)]
        ) else {
            return .failed
        }
        let request = makeRequest(url: url, accept: "application/json", timeout: Self.tier1Budget)
        switch await httpGet(request) {
        case .failure:
            return .failed
        case .success(let response):
            if response.status == 429 || response.status == 503 {
                applyBackoff(.lrcRed, retryAfter: response.header("Retry-After"))
                return .failed
            }
            if response.status == 404 { return .hits([]) }
            guard response.status == 200 else { return .failed }
            guard let decoded = try? JSONDecoder().decode(LRCRedSearchResponse.self, from: response.body) else {
                return .failed
            }
            return .hits(rankLRCRedHits(decoded.hits ?? [], query: query))
        }
    }

    private func lrcRedFetch(hit: LRCRedHit, query: LyricsQuery) async -> LRCFetchResult {
        guard let isrc = Self.validISRC(hit.isrc) else { return .none }

        // Word-timed TTML first, line-timed LRC second.
        let ttmlURL = Self.lrcRedRoot.appendingPathComponent("s").appendingPathComponent("\(isrc).ttml")
        let ttmlRequest = makeRequest(
            url: ttmlURL,
            accept: "application/ttml+xml, text/xml;q=0.9, */*;q=0.5",
            timeout: Self.tier1Budget
        )
        switch await httpGet(ttmlRequest) {
        case .failure:
            return .failed
        case .success(let response):
            if response.status == 429 || response.status == 503 {
                applyBackoff(.lrcRed, retryAfter: response.header("Retry-After"))
                return .failed
            }
            if response.status != 404 && response.status != 200 {
                return .failed
            }
            if response.status == 200,
               let xml = String(data: response.body, encoding: .utf8),
               !xml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let document = LyricsParser.parseTTMLDocument(xml),
               !document.lines.isEmpty {
                let parsed = Lyrics(
                    source: "lrc.red",
                    synced: document.lines.contains { $0.timeMS != nil },
                    instrumental: false,
                    lines: document.lines
                )
                if let applied = lrcRedApply(parsed, query: query, ttmlDuration: document.bodyDuration) {
                    return .lyrics(applied)
                }
                return .none
            }
        }

        let lrcURL = Self.lrcRedRoot.appendingPathComponent("s").appendingPathComponent("\(isrc).lrc")
        let lrcRequest = makeRequest(
            url: lrcURL,
            accept: "text/plain, */*;q=0.5",
            timeout: Self.tier1Budget
        )
        switch await httpGet(lrcRequest) {
        case .failure:
            return .failed
        case .success(let response):
            if response.status == 429 || response.status == 503 {
                applyBackoff(.lrcRed, retryAfter: response.header("Retry-After"))
                return .failed
            }
            if response.status == 404 { return .none }
            guard response.status == 200 else { return .failed }
            guard let text = String(data: response.body, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .none
            }
            let parsed = LyricsParser.parseLRC(text, source: "lrc.red")
            guard !parsed.lines.isEmpty else { return .none }
            if let applied = lrcRedApply(parsed, query: query, ttmlDuration: nil) {
                return .lyrics(applied)
            }
            return .none
        }
    }

    private func lrcRedApply(_ lyrics: Lyrics, query: LyricsQuery, ttmlDuration: Double?) -> Lyrics? {
        let candidate = LyricsCandidate(
            title: query.title,
            artists: query.artists,
            duration: ttmlDuration ?? query.duration
        )
        if let timing = LyricsMatcher.match(query: query, candidate: candidate) {
            return timing.apply(to: lyrics)
        }
        if query.variant {
            return LyricsMatcher.stripTiming(lyrics)
        }
        return nil
    }

    private func rankLRCRedHits(_ hits: [LRCRedHit], query: LyricsQuery) -> [LRCRedHit] {
        let wantedTitle = LyricsMatcher.normalize(query.title)
        let wantedText = " " + wantedTitle + " "
        let wantedAlbum = query.album.map { LyricsMatcher.normalize($0) } ?? ""

        struct Ranked {
            let hit: LRCRedHit
            let exactTitle: Bool
            let byModel: Bool
            let albumMatch: Bool
            let durationDiff: Double
            let index: Int
        }

        var ranked: [Ranked] = []
        for (index, hit) in hits.enumerated() {
            guard Self.validISRC(hit.isrc) != nil else { continue }
            if !query.artists.isEmpty && !LyricsMatcher.artistsOverlap(query.artists, hit.artist ?? "") {
                continue
            }
            let hitTitle = hit.title ?? ""
            let hitText = " " + LyricsMatcher.normalize(hitTitle) + " "
            if Self.versionWordMismatch(wanted: wantedText, got: hitText) { continue }

            let cleanedHitTitle = LyricsMatcher.cleanTitle(hitTitle).title
            let normalizedHitTitle = LyricsMatcher.normalize(cleanedHitTitle)
            let exactTitle = normalizedHitTitle == wantedTitle
            if !exactTitle,
               LyricsMatcher.diceSimilarity(wantedTitle, normalizedHitTitle) < Self.lrcRedMinSimilarity {
                continue
            }

            var durationDiff = Double.infinity
            if let ours = query.duration, let theirs = hit.duration, theirs > 0 {
                durationDiff = abs(theirs - ours)
                if durationDiff > Self.lrcRedLengthSlack && !query.variant { continue }
            }

            var albumMatch = false
            if !wantedAlbum.isEmpty, let album = hit.album {
                albumMatch = LyricsMatcher.diceSimilarity(wantedAlbum, album) >= 0.8
            }

            ranked.append(Ranked(
                hit: hit,
                exactTitle: exactTitle,
                byModel: hit.byModel ?? false,
                albumMatch: albumMatch,
                durationDiff: durationDiff,
                index: index
            ))
        }
        ranked.sort { a, b in
            if a.exactTitle != b.exactTitle { return a.exactTitle }
            if a.byModel != b.byModel { return !a.byModel }
            if a.albumMatch != b.albumMatch { return a.albumMatch }
            if a.durationDiff != b.durationDiff { return a.durationDiff < b.durationDiff }
            return a.index < b.index
        }
        return ranked.map { $0.hit }
    }

    private static let lrcRedVersionWords = [
        "remix", "live", "instrumental", "inst", "acoustic", "karaoke", "cover",
        "sped up", "slowed", "nightcore", "reverb", "8d", "extended",
    ]

    private static func versionWordMismatch(wanted: String, got: String) -> Bool {
        for word in lrcRedVersionWords {
            let needle = " " + word + " "
            if wanted.contains(needle) != got.contains(needle) { return true }
        }
        return false
    }

    /// Validates an ISRC (`^[A-Z0-9]{12}$`, case-insensitive) and returns its
    /// canonical uppercase form.
    private static func validISRC(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.unicodeScalars.count == 12 else {
            return nil
        }
        var upper = ""
        for scalar in raw.unicodeScalars {
            let isUpper = scalar.value >= 65 && scalar.value <= 90
            let isLower = scalar.value >= 97 && scalar.value <= 122
            let isDigit = scalar.value >= 48 && scalar.value <= 57
            if isUpper || isDigit {
                upper.unicodeScalars.append(scalar)
            } else if isLower {
                upper.unicodeScalars.append(Unicode.Scalar(scalar.value - 32)!)
            } else {
                return nil
            }
        }
        return upper
    }

    // MARK: - Backoff

    private func isCooling(_ host: Host) -> Bool {
        let retryAt: Date?
        switch host {
        case .lrclib: retryAt = lrclibRetryAt
        case .lrcRed: retryAt = lrcRedRetryAt
        }
        guard let retryAt else { return false }
        return now() < retryAt
    }

    private func applyBackoff(_ host: Host, retryAfter: String?) {
        let current = now()
        let delay = Self.retryAfterDelay(retryAfter, now: current) ?? Self.defaultRetryDelay
        let until = current.addingTimeInterval(delay)
        switch host {
        case .lrclib: lrclibRetryAt = until
        case .lrcRed: lrcRedRetryAt = until
        }
    }

    /// Reads a `Retry-After` header value (delay seconds or HTTP date) into a
    /// positive delay. `nil` means the caller should use its default backoff.
    private static func retryAfterDelay(_ value: String?, now: Date) -> TimeInterval? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = Int(raw) {
            return seconds > 0 ? TimeInterval(seconds) : nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            let wait = date.timeIntervalSince(now)
            if wait > 0 { return wait }
        }
        return nil
    }

    // MARK: - HTTP

    private struct HTTPResult {
        let status: Int
        let headers: [AnyHashable: Any]
        let body: Data

        func header(_ name: String) -> String? {
            for (key, value) in headers {
                if let key = key as? String, key.caseInsensitiveCompare(name) == .orderedSame {
                    return value as? String
                }
            }
            return nil
        }
    }

    private enum HTTPFailure: Error {
        case transport
        case cancelled
    }

    private static func url(base: URL, items: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = items
        return components.url
    }

    private func makeRequest(url: URL, accept: String?, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        return request
    }

    private func httpGet(_ request: URLRequest) async -> Result<HTTPResult, HTTPFailure> {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(.transport)
            }
            return .success(HTTPResult(
                status: http.statusCode,
                headers: http.allHeaderFields,
                body: data
            ))
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch let error as URLError where error.code == .cancelled {
            return .failure(.cancelled)
        } catch {
            return .failure(.transport)
        }
    }
}
