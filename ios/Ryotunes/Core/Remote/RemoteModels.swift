import Foundation

// MARK: - Shared display helpers

/// Wire rating values used by Go (`model.Rating`).
enum RemoteRating: String, Codable, CaseIterable, Sendable {
    case like
    case dislike
    case indifferent

    var appRating: Rating {
        switch self {
        case .like: return .liked
        case .dislike: return .disliked
        case .indifferent: return .none
        }
    }

    static func from(_ rating: Rating) -> RemoteRating {
        switch rating {
        case .liked: return .like
        case .disliked: return .dislike
        case .none: return .indifferent
        }
    }
}

/// Display and wire helpers shared by tracks and browse cards.
enum RemoteTrackFormat {
    /// Parses Go's `m:ss` / `h:mm:ss` duration labels into seconds.
    static func seconds(fromDuration raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":").map(String.init)
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 {
            guard let value = Double(parts[0]) else { return nil }
            return max(0, value)
        }
        var total: Double = 0
        var multiplier: Double = 1
        for part in parts.reversed() {
            guard let value = Double(part) else { return nil }
            total += value * multiplier
            multiplier *= 60
        }
        return max(0, total)
    }

    static func artworkURL(from raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    /// Infers the catalogue source from a wire ID prefix (matches Go
    /// `model.ProviderOf` for the prefixes the phone sees).
    static func source(forID id: String) -> ProviderID {
        if id.hasPrefix("sc:") { return .soundcloud }
        if id.hasPrefix("tidal:") { return .tidal }
        if id.hasPrefix("spotify:") { return .spotify }
        if id.hasPrefix("LOCAL") { return .local }
        if id.hasPrefix("RYOTUNES_RADIO:") { return .radio }
        return .youtube
    }

    static func splitArtists(_ artists: String) -> [String] {
        artists.components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Core wire models

/// Go `model.Artist` (`{text, id?}`).
struct RemoteArtist: Codable, Equatable, Hashable, Sendable {
    var text: String
    var id: String?

    init(text: String, id: String? = nil) {
        self.text = text
        self.id = id
    }

    private enum CodingKeys: String, CodingKey {
        case text, id
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        id = try container.decodeIfPresent(String.self, forKey: .id)
    }
}

/// Go `model.Track` (snake_case) with its original JSON preserved so RPC
/// params (`play {item}`, `add_to_queue {items}`, `play_next {items}`,
/// `play_playlist {items}`) send the daemon's own track shape unchanged.
struct RemoteTrack: Identifiable, Codable, Equatable, Hashable, Sendable {
    let videoID: String
    let title: String
    let artists: String
    let artistID: String?
    let artistRuns: [RemoteArtist]?
    let album: String?
    let albumID: String?
    let duration: String?
    let playCount: String?
    let thumbnail: String?
    let setVideoID: String?
    let addedBy: String?
    let addedByAvatar: String?
    let rating: String?
    let queuedBy: String?
    let queued: Bool
    let queuedEnd: Bool
    let queuedFrom: String?
    let autoplay: Bool
    let isVideo: Bool
    let isUpload: Bool
    let explicit: Bool
    let plays: String?
    let likes: String?
    let genre: String?
    /// The exact JSON object received from the computer (`.null` when the
    /// track was built locally).
    let raw: JSONValue

    var id: String { videoID }

    init(
        videoID: String,
        title: String,
        artists: String = "",
        artistID: String? = nil,
        artistRuns: [RemoteArtist]? = nil,
        album: String? = nil,
        albumID: String? = nil,
        duration: String? = nil,
        playCount: String? = nil,
        thumbnail: String? = nil,
        setVideoID: String? = nil,
        addedBy: String? = nil,
        addedByAvatar: String? = nil,
        rating: String? = nil,
        queuedBy: String? = nil,
        queued: Bool = false,
        queuedEnd: Bool = false,
        queuedFrom: String? = nil,
        autoplay: Bool = false,
        isVideo: Bool = false,
        isUpload: Bool = false,
        explicit: Bool = false,
        plays: String? = nil,
        likes: String? = nil,
        genre: String? = nil,
        raw: JSONValue = .null
    ) {
        self.videoID = videoID
        self.title = title
        self.artists = artists
        self.artistID = artistID
        self.artistRuns = artistRuns
        self.album = album
        self.albumID = albumID
        self.duration = duration
        self.playCount = playCount
        self.thumbnail = thumbnail
        self.setVideoID = setVideoID
        self.addedBy = addedBy
        self.addedByAvatar = addedByAvatar
        self.rating = rating
        self.queuedBy = queuedBy
        self.queued = queued
        self.queuedEnd = queuedEnd
        self.queuedFrom = queuedFrom
        self.autoplay = autoplay
        self.isVideo = isVideo
        self.isUpload = isUpload
        self.explicit = explicit
        self.plays = plays
        self.likes = likes
        self.genre = genre
        self.raw = raw
    }

    private enum CodingKeys: String, CodingKey {
        case videoID = "video_id"
        case title, artists
        case artistID = "artist_id"
        case artistRuns = "artist_runs"
        case album
        case albumID = "album_id"
        case duration
        case playCount = "play_count"
        case thumbnail
        case setVideoID = "set_video_id"
        case addedBy = "added_by"
        case addedByAvatar = "added_by_avatar"
        case rating
        case queuedBy = "queued_by"
        case queued
        case queuedEnd = "queued_end"
        case queuedFrom = "queued_from"
        case autoplay
        case isVideo = "is_video"
        case isUpload = "is_upload"
        case explicit
        case plays, likes, genre
    }

    init(from decoder: Decoder) throws {
        let raw = try JSONValue(from: decoder)
        self.raw = raw
        let container = try decoder.container(keyedBy: CodingKeys.self)
        videoID = try container.decodeIfPresent(String.self, forKey: .videoID) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        artists = try container.decodeIfPresent(String.self, forKey: .artists) ?? ""
        artistID = try container.decodeIfPresent(String.self, forKey: .artistID)
        artistRuns = try container.decodeIfPresent([RemoteArtist].self, forKey: .artistRuns)
        album = try container.decodeIfPresent(String.self, forKey: .album)
        albumID = try container.decodeIfPresent(String.self, forKey: .albumID)
        duration = try container.decodeIfPresent(String.self, forKey: .duration)
        playCount = try container.decodeIfPresent(String.self, forKey: .playCount)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        setVideoID = try container.decodeIfPresent(String.self, forKey: .setVideoID)
        addedBy = try container.decodeIfPresent(String.self, forKey: .addedBy)
        addedByAvatar = try container.decodeIfPresent(String.self, forKey: .addedByAvatar)
        rating = try container.decodeIfPresent(String.self, forKey: .rating)
        queuedBy = try container.decodeIfPresent(String.self, forKey: .queuedBy)
        queued = try container.decodeIfPresent(Bool.self, forKey: .queued) ?? false
        queuedEnd = try container.decodeIfPresent(Bool.self, forKey: .queuedEnd) ?? false
        queuedFrom = try container.decodeIfPresent(String.self, forKey: .queuedFrom)
        autoplay = try container.decodeIfPresent(Bool.self, forKey: .autoplay) ?? false
        isVideo = try container.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        isUpload = try container.decodeIfPresent(Bool.self, forKey: .isUpload) ?? false
        explicit = try container.decodeIfPresent(Bool.self, forKey: .explicit) ?? false
        plays = try container.decodeIfPresent(String.self, forKey: .plays)
        likes = try container.decodeIfPresent(String.self, forKey: .likes)
        genre = try container.decodeIfPresent(String.self, forKey: .genre)
    }

    func encode(to encoder: Encoder) throws {
        if case .object = raw {
            try raw.encode(to: encoder)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(videoID, forKey: .videoID)
        try container.encode(title, forKey: .title)
        try container.encode(artists, forKey: .artists)
        try container.encodeIfPresent(artistID, forKey: .artistID)
        try container.encodeIfPresent(artistRuns, forKey: .artistRuns)
        try container.encodeIfPresent(album, forKey: .album)
        try container.encodeIfPresent(albumID, forKey: .albumID)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(playCount, forKey: .playCount)
        try container.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try container.encodeIfPresent(setVideoID, forKey: .setVideoID)
        try container.encodeIfPresent(addedBy, forKey: .addedBy)
        try container.encodeIfPresent(addedByAvatar, forKey: .addedByAvatar)
        try container.encodeIfPresent(rating, forKey: .rating)
        try container.encodeIfPresent(queuedBy, forKey: .queuedBy)
        try container.encode(queued, forKey: .queued)
        try container.encode(queuedEnd, forKey: .queuedEnd)
        try container.encodeIfPresent(queuedFrom, forKey: .queuedFrom)
        try container.encode(autoplay, forKey: .autoplay)
        try container.encode(isVideo, forKey: .isVideo)
        try container.encode(isUpload, forKey: .isUpload)
        try container.encode(explicit, forKey: .explicit)
        try container.encodeIfPresent(plays, forKey: .plays)
        try container.encodeIfPresent(likes, forKey: .likes)
        try container.encodeIfPresent(genre, forKey: .genre)
    }

    // MARK: - Display helpers

    var jsonValue: JSONValue {
        if case .object = raw { return raw }
        if let data = try? JSONEncoder().encode(self),
           let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
            return value
        }
        return .object([
            "video_id": .string(videoID),
            "title": .string(title),
            "artists": .string(artists)
        ])
    }

    var artistsList: [String] {
        let split = RemoteTrackFormat.splitArtists(artists)
        if !split.isEmpty { return split }
        if let artistRuns {
            let runs = artistRuns.map(\.text).filter { !$0.isEmpty }
            if !runs.isEmpty { return runs }
        }
        return []
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : title
    }

    var displayArtists: String {
        let list = artistsList
        return list.isEmpty ? "Unknown artist" : list.joined(separator: ", ")
    }

    var durationSeconds: Double {
        RemoteTrackFormat.seconds(fromDuration: duration) ?? 0
    }

    var artworkURL: URL? {
        RemoteTrackFormat.artworkURL(from: thumbnail)
    }

    var source: ProviderID {
        RemoteTrackFormat.source(forID: videoID)
    }

    var ratingValue: RemoteRating? {
        guard let rating else { return nil }
        return RemoteRating(rawValue: rating)
    }

    var appRating: Rating {
        ratingValue?.appRating ?? .none
    }

    static func source(forID id: String) -> ProviderID {
        RemoteTrackFormat.source(forID: id)
    }

    static func durationSeconds(from raw: String?) -> Double? {
        RemoteTrackFormat.seconds(fromDuration: raw)
    }

    static func artworkURL(from raw: String?) -> URL? {
        RemoteTrackFormat.artworkURL(from: raw)
    }
}

/// Go `model.PlaybackTrack` (camelCase now-playing projection).
struct RemotePlaybackTrack: Decodable, Identifiable, Equatable, Sendable {
    let isUpload: Bool
    let videoID: String
    let title: String
    let artists: String
    let artistID: String?
    let artistRuns: [RemoteArtist]?
    let thumbnail: String?
    let duration: String?
    let streamClient: String
    let rating: String?
    let plays: String?
    let likes: String?
    let genre: String?

    var id: String { videoID }

    private enum CodingKeys: String, CodingKey {
        case isUpload
        case videoID = "videoId"
        case title, artists
        case artistID = "artistId"
        case artistRuns
        case thumbnail, duration
        case streamClient
        case rating, plays, likes, genre
    }

    init(
        isUpload: Bool = false,
        videoID: String,
        title: String,
        artists: String = "",
        artistID: String? = nil,
        artistRuns: [RemoteArtist]? = nil,
        thumbnail: String? = nil,
        duration: String? = nil,
        streamClient: String = "",
        rating: String? = nil,
        plays: String? = nil,
        likes: String? = nil,
        genre: String? = nil
    ) {
        self.isUpload = isUpload
        self.videoID = videoID
        self.title = title
        self.artists = artists
        self.artistID = artistID
        self.artistRuns = artistRuns
        self.thumbnail = thumbnail
        self.duration = duration
        self.streamClient = streamClient
        self.rating = rating
        self.plays = plays
        self.likes = likes
        self.genre = genre
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isUpload = try container.decodeIfPresent(Bool.self, forKey: .isUpload) ?? false
        videoID = try container.decodeIfPresent(String.self, forKey: .videoID) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        artists = try container.decodeIfPresent(String.self, forKey: .artists) ?? ""
        artistID = try container.decodeIfPresent(String.self, forKey: .artistID)
        artistRuns = try container.decodeIfPresent([RemoteArtist].self, forKey: .artistRuns)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        duration = try container.decodeIfPresent(String.self, forKey: .duration)
        streamClient = try container.decodeIfPresent(String.self, forKey: .streamClient) ?? ""
        rating = try container.decodeIfPresent(String.self, forKey: .rating)
        plays = try container.decodeIfPresent(String.self, forKey: .plays)
        likes = try container.decodeIfPresent(String.self, forKey: .likes)
        genre = try container.decodeIfPresent(String.self, forKey: .genre)
    }

    var artistsList: [String] {
        let split = RemoteTrackFormat.splitArtists(artists)
        if !split.isEmpty { return split }
        if let artistRuns {
            let runs = artistRuns.map(\.text).filter { !$0.isEmpty }
            if !runs.isEmpty { return runs }
        }
        return []
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : title
    }

    var displayArtists: String {
        let list = artistsList
        return list.isEmpty ? "Unknown artist" : list.joined(separator: ", ")
    }

    var durationSeconds: Double {
        RemoteTrackFormat.seconds(fromDuration: duration) ?? 0
    }

    var artworkURL: URL? {
        RemoteTrackFormat.artworkURL(from: thumbnail)
    }

    var source: ProviderID {
        RemoteTrackFormat.source(forID: videoID)
    }

    var ratingValue: RemoteRating? {
        guard let rating else { return nil }
        return RemoteRating(rawValue: rating)
    }

    var appRating: Rating {
        ratingValue?.appRating ?? .none
    }
}

/// Go `model.PlaybackSnapshot`.
struct RemotePlaybackSnapshot: Decodable, Equatable, Sendable {
    let now: RemotePlaybackTrack?
    let paused: Bool
    let position: Double
    let duration: Double
    let volume: Int
    let stopAfterCurrent: Bool

    init(
        now: RemotePlaybackTrack? = nil,
        paused: Bool = true,
        position: Double = 0,
        duration: Double = 0,
        volume: Int = 100,
        stopAfterCurrent: Bool = false
    ) {
        self.now = now
        self.paused = paused
        self.position = position
        self.duration = duration
        self.volume = volume
        self.stopAfterCurrent = stopAfterCurrent
    }

    private enum CodingKeys: String, CodingKey {
        case now, paused, position, duration, volume, stopAfterCurrent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        now = try container.decodeIfPresent(RemotePlaybackTrack.self, forKey: .now)
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? true
        position = try container.decodeIfPresent(Double.self, forKey: .position) ?? 0
        duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        volume = try container.decodeIfPresent(Int.self, forKey: .volume) ?? 100
        stopAfterCurrent = try container.decodeIfPresent(Bool.self, forKey: .stopAfterCurrent) ?? false
    }
}

/// Go `model.QueueSnapshot`.
struct RemoteQueueSnapshot: Decodable, Equatable, Sendable {
    let items: [RemoteTrack]
    let currentIndex: Int
    let playedFrom: Int
    let shuffle: Bool
    let repeatMode: RepeatMode
    let sourceName: String?

    init(
        items: [RemoteTrack] = [],
        currentIndex: Int = -1,
        playedFrom: Int = 0,
        shuffle: Bool = false,
        repeatMode: RepeatMode = .off,
        sourceName: String? = nil
    ) {
        self.items = items
        self.currentIndex = currentIndex
        self.playedFrom = playedFrom
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        self.sourceName = sourceName
    }

    private enum CodingKeys: String, CodingKey {
        case items, currentIndex, playedFrom, shuffle
        case repeatMode = "repeat"
        case sourceName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([RemoteTrack].self, forKey: .items) ?? []
        currentIndex = try container.decodeIfPresent(Int.self, forKey: .currentIndex) ?? -1
        playedFrom = try container.decodeIfPresent(Int.self, forKey: .playedFrom) ?? 0
        shuffle = try container.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        let repeatRaw = try container.decodeIfPresent(String.self, forKey: .repeatMode) ?? "off"
        repeatMode = RepeatMode(rawValue: repeatRaw) ?? .off
        sourceName = try container.decodeIfPresent(String.self, forKey: .sourceName)
    }
}

/// Go `model.QueueIndex` (compact queue pointer patch).
struct RemoteQueueIndex: Decodable, Equatable, Sendable {
    let currentIndex: Int
    let playedFrom: Int
    let shuffle: Bool
    let repeatMode: RepeatMode
    let sourceName: String?
    let current: RemoteTrack?

    init(
        currentIndex: Int = -1,
        playedFrom: Int = 0,
        shuffle: Bool = false,
        repeatMode: RepeatMode = .off,
        sourceName: String? = nil,
        current: RemoteTrack? = nil
    ) {
        self.currentIndex = currentIndex
        self.playedFrom = playedFrom
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        self.sourceName = sourceName
        self.current = current
    }

    private enum CodingKeys: String, CodingKey {
        case currentIndex, playedFrom, shuffle
        case repeatMode = "repeat"
        case sourceName
        case current
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        currentIndex = try container.decodeIfPresent(Int.self, forKey: .currentIndex) ?? -1
        playedFrom = try container.decodeIfPresent(Int.self, forKey: .playedFrom) ?? 0
        shuffle = try container.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        let repeatRaw = try container.decodeIfPresent(String.self, forKey: .repeatMode) ?? "off"
        repeatMode = RepeatMode(rawValue: repeatRaw) ?? .off
        sourceName = try container.decodeIfPresent(String.self, forKey: .sourceName)
        current = try container.decodeIfPresent(RemoteTrack.self, forKey: .current)
    }
}

// MARK: - Browse, search and page models

enum RemoteBrowseKind: String, Codable, Sendable {
    case song
    case album
    case playlist
    case artist
    case station
    case video
    case mix
    case other

    init(wire: String) {
        self = RemoteBrowseKind(rawValue: wire) ?? .other
    }
}

/// Go `model.BrowseItem` (mixed camelCase tags: `artistRuns`, `playCount`,
/// `isVideo`, `isUpload`).
struct RemoteBrowseItem: Decodable, Identifiable, Equatable, Sendable {
    let kind: String
    let id: String
    let title: String
    let subtitle: String?
    let thumbnail: String?
    let duration: String?
    let artistRuns: [RemoteArtist]?
    let playCount: String?
    let isVideo: Bool
    let isUpload: Bool
    let explicit: Bool
    let editable: Bool
    let owned: Bool
    let rating: String?

    private enum CodingKeys: String, CodingKey {
        case kind, id, title, subtitle, thumbnail, duration
        case artistRuns, playCount, isVideo, isUpload, explicit
        case editable, owned, rating
    }

    init(
        kind: String,
        id: String,
        title: String,
        subtitle: String? = nil,
        thumbnail: String? = nil,
        duration: String? = nil,
        artistRuns: [RemoteArtist]? = nil,
        playCount: String? = nil,
        isVideo: Bool = false,
        isUpload: Bool = false,
        explicit: Bool = false,
        editable: Bool = false,
        owned: Bool = false,
        rating: String? = nil
    ) {
        self.kind = kind
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.thumbnail = thumbnail
        self.duration = duration
        self.artistRuns = artistRuns
        self.playCount = playCount
        self.isVideo = isVideo
        self.isUpload = isUpload
        self.explicit = explicit
        self.editable = editable
        self.owned = owned
        self.rating = rating
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        duration = try container.decodeIfPresent(String.self, forKey: .duration)
        artistRuns = try container.decodeIfPresent([RemoteArtist].self, forKey: .artistRuns)
        playCount = try container.decodeIfPresent(String.self, forKey: .playCount)
        isVideo = try container.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        isUpload = try container.decodeIfPresent(Bool.self, forKey: .isUpload) ?? false
        explicit = try container.decodeIfPresent(Bool.self, forKey: .explicit) ?? false
        editable = try container.decodeIfPresent(Bool.self, forKey: .editable) ?? false
        owned = try container.decodeIfPresent(Bool.self, forKey: .owned) ?? false
        rating = try container.decodeIfPresent(String.self, forKey: .rating)
    }

    var browseKind: RemoteBrowseKind { RemoteBrowseKind(wire: kind) }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : title
    }

    var displaySubtitle: String? {
        guard let subtitle else { return nil }
        let trimmed = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : subtitle
    }

    var artistsList: [String] {
        guard let artistRuns else { return [] }
        return artistRuns.map(\.text).filter { !$0.isEmpty }
    }

    var displayArtists: String {
        let list = artistsList
        return list.isEmpty ? "Unknown artist" : list.joined(separator: ", ")
    }

    var durationSeconds: Double {
        RemoteTrackFormat.seconds(fromDuration: duration) ?? 0
    }

    var artworkURL: URL? {
        RemoteTrackFormat.artworkURL(from: thumbnail)
    }

    var source: ProviderID {
        RemoteTrackFormat.source(forID: id)
    }

    var ratingValue: RemoteRating? {
        guard let rating else { return nil }
        return RemoteRating(rawValue: rating)
    }
}

/// Go `model.Shelf`.
struct RemoteShelf: Decodable, Equatable, Sendable {
    let title: String
    let titleIsArtist: Bool
    let items: [RemoteBrowseItem]
    let moreBrowseID: String?
    let moreParams: String?

    private enum CodingKeys: String, CodingKey {
        case title, titleIsArtist, items
        case moreBrowseID = "moreBrowseId"
        case moreParams
    }

    init(
        title: String,
        titleIsArtist: Bool = false,
        items: [RemoteBrowseItem] = [],
        moreBrowseID: String? = nil,
        moreParams: String? = nil
    ) {
        self.title = title
        self.titleIsArtist = titleIsArtist
        self.items = items
        self.moreBrowseID = moreBrowseID
        self.moreParams = moreParams
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        titleIsArtist = try container.decodeIfPresent(Bool.self, forKey: .titleIsArtist) ?? false
        items = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .items) ?? []
        moreBrowseID = try container.decodeIfPresent(String.self, forKey: .moreBrowseID)
        moreParams = try container.decodeIfPresent(String.self, forKey: .moreParams)
    }
}

/// Go `model.FeedChip`.
struct RemoteFeedChip: Decodable, Equatable, Sendable {
    let title: String
    let params: String

    init(title: String, params: String) {
        self.title = title
        self.params = params
    }

    private enum CodingKeys: String, CodingKey {
        case title, params
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        params = try container.decodeIfPresent(String.self, forKey: .params) ?? ""
    }
}

/// Go `model.Feed`.
struct RemoteFeed: Decodable, Equatable, Sendable {
    let chips: [RemoteFeedChip]
    let sections: [RemoteShelf]
    let continuation: String?

    init(
        chips: [RemoteFeedChip] = [],
        sections: [RemoteShelf] = [],
        continuation: String? = nil
    ) {
        self.chips = chips
        self.sections = sections
        self.continuation = continuation
    }

    private enum CodingKeys: String, CodingKey {
        case chips, sections, continuation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chips = try container.decodeIfPresent([RemoteFeedChip].self, forKey: .chips) ?? []
        sections = try container.decodeIfPresent([RemoteShelf].self, forKey: .sections) ?? []
        continuation = try container.decodeIfPresent(String.self, forKey: .continuation)
    }

    var isEmpty: Bool { sections.isEmpty }
}

/// Go `model.PlaylistSortMenu`.
struct RemotePlaylistSortMenu: Decodable, Equatable, Sendable {
    let selected: String?
    let editable: Bool

    init(selected: String? = nil, editable: Bool = false) {
        self.selected = selected
        self.editable = editable
    }

    private enum CodingKeys: String, CodingKey {
        case selected, editable
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selected = try container.decodeIfPresent(String.self, forKey: .selected)
        editable = try container.decodeIfPresent(Bool.self, forKey: .editable) ?? false
    }
}

/// Go `model.PlaylistPage` (also the `AlbumPage` alias).
struct RemotePlaylistPage: Decodable, Equatable, Sendable {
    let title: String?
    let subtitle: String?
    let thumbnail: String?
    let description: String?
    let privacy: String?
    let cover: String?
    let items: [RemoteTrack]
    let continuation: String?
    let owned: Bool
    let collaborative: Bool
    let sortMenu: RemotePlaylistSortMenu?
    let total: Int?

    init(
        title: String? = nil,
        subtitle: String? = nil,
        thumbnail: String? = nil,
        description: String? = nil,
        privacy: String? = nil,
        cover: String? = nil,
        items: [RemoteTrack] = [],
        continuation: String? = nil,
        owned: Bool = false,
        collaborative: Bool = false,
        sortMenu: RemotePlaylistSortMenu? = nil,
        total: Int? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.thumbnail = thumbnail
        self.description = description
        self.privacy = privacy
        self.cover = cover
        self.items = items
        self.continuation = continuation
        self.owned = owned
        self.collaborative = collaborative
        self.sortMenu = sortMenu
        self.total = total
    }

    private enum CodingKeys: String, CodingKey {
        case title, subtitle, thumbnail, description, privacy, cover
        case items, continuation, owned, collaborative, sortMenu, total
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        privacy = try container.decodeIfPresent(String.self, forKey: .privacy)
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        items = try container.decodeIfPresent([RemoteTrack].self, forKey: .items) ?? []
        continuation = try container.decodeIfPresent(String.self, forKey: .continuation)
        owned = try container.decodeIfPresent(Bool.self, forKey: .owned) ?? false
        collaborative = try container.decodeIfPresent(Bool.self, forKey: .collaborative) ?? false
        sortMenu = try container.decodeIfPresent(RemotePlaylistSortMenu.self, forKey: .sortMenu)
        total = try container.decodeIfPresent(Int.self, forKey: .total)
    }

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return "Playlist"
    }

    var displaySubtitle: String? {
        guard let subtitle, !subtitle.isEmpty else { return nil }
        return subtitle
    }

    var displayThumbnail: String? {
        if let cover, !cover.isEmpty { return cover }
        return thumbnail
    }

    var artworkURL: URL? {
        RemoteTrackFormat.artworkURL(from: displayThumbnail)
    }
}

/// Go `model.ArtistSection`.
struct RemoteArtistSection: Decodable, Equatable, Sendable {
    let title: String
    let items: [RemoteBrowseItem]
    let moreBrowseID: String?
    let moreParams: String?

    private enum CodingKeys: String, CodingKey {
        case title, items
        case moreBrowseID = "moreBrowseId"
        case moreParams
    }

    init(
        title: String,
        items: [RemoteBrowseItem] = [],
        moreBrowseID: String? = nil,
        moreParams: String? = nil
    ) {
        self.title = title
        self.items = items
        self.moreBrowseID = moreBrowseID
        self.moreParams = moreParams
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        items = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .items) ?? []
        moreBrowseID = try container.decodeIfPresent(String.self, forKey: .moreBrowseID)
        moreParams = try container.decodeIfPresent(String.self, forKey: .moreParams)
    }
}

/// Go `model.ArtistPage`.
struct RemoteArtistPage: Decodable, Equatable, Sendable {
    let name: String?
    let thumbnail: String?
    let description: String?
    let subscribers: String?
    let monthlyListeners: String?
    let channelID: String
    let subscribed: Bool
    let radioPlaylistID: String?
    let topSongs: [RemoteTrack]
    let topSongsID: String?
    let sections: [RemoteArtistSection]

    init(
        name: String? = nil,
        thumbnail: String? = nil,
        description: String? = nil,
        subscribers: String? = nil,
        monthlyListeners: String? = nil,
        channelID: String = "",
        subscribed: Bool = false,
        radioPlaylistID: String? = nil,
        topSongs: [RemoteTrack] = [],
        topSongsID: String? = nil,
        sections: [RemoteArtistSection] = []
    ) {
        self.name = name
        self.thumbnail = thumbnail
        self.description = description
        self.subscribers = subscribers
        self.monthlyListeners = monthlyListeners
        self.channelID = channelID
        self.subscribed = subscribed
        self.radioPlaylistID = radioPlaylistID
        self.topSongs = topSongs
        self.topSongsID = topSongsID
        self.sections = sections
    }

    private enum CodingKeys: String, CodingKey {
        case name, thumbnail, description, subscribers, monthlyListeners
        case channelID = "channelId"
        case subscribed
        case radioPlaylistID = "radioPlaylistId"
        case topSongs
        case topSongsID = "topSongsId"
        case sections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        subscribers = try container.decodeIfPresent(String.self, forKey: .subscribers)
        monthlyListeners = try container.decodeIfPresent(String.self, forKey: .monthlyListeners)
        channelID = try container.decodeIfPresent(String.self, forKey: .channelID) ?? ""
        subscribed = try container.decodeIfPresent(Bool.self, forKey: .subscribed) ?? false
        radioPlaylistID = try container.decodeIfPresent(String.self, forKey: .radioPlaylistID)
        topSongs = try container.decodeIfPresent([RemoteTrack].self, forKey: .topSongs) ?? []
        topSongsID = try container.decodeIfPresent(String.self, forKey: .topSongsID)
        sections = try container.decodeIfPresent([RemoteArtistSection].self, forKey: .sections) ?? []
    }

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return "Artist"
    }

    var artworkURL: URL? {
        RemoteTrackFormat.artworkURL(from: thumbnail)
    }
}

/// Go `model.SearchPage` (`search_page` / `search_page_more`).
struct RemoteSearchPage: Decodable, Equatable, Sendable {
    let items: [RemoteTrack]
    let continuation: String?

    init(items: [RemoteTrack] = [], continuation: String? = nil) {
        self.items = items
        self.continuation = continuation
    }

    private enum CodingKeys: String, CodingKey {
        case items, continuation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([RemoteTrack].self, forKey: .items) ?? []
        continuation = try container.decodeIfPresent(String.self, forKey: .continuation)
    }
}

/// Go `model.CardsPage` (`search_cards_page` / `search_cards_more`).
struct RemoteCardsPage: Decodable, Equatable, Sendable {
    let items: [RemoteBrowseItem]
    let continuation: String?

    init(items: [RemoteBrowseItem] = [], continuation: String? = nil) {
        self.items = items
        self.continuation = continuation
    }

    private enum CodingKeys: String, CodingKey {
        case items, continuation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .items) ?? []
        continuation = try container.decodeIfPresent(String.self, forKey: .continuation)
    }
}

/// Go `model.SearchAll` (`search_all` / `search_all_more`).
struct RemoteSearchAll: Decodable, Equatable, Sendable {
    let top: [RemoteBrowseItem]
    let songs: [RemoteBrowseItem]
    let albums: [RemoteBrowseItem]
    let artists: [RemoteBrowseItem]
    let playlists: [RemoteBrowseItem]
    let continuation: String?

    init(
        top: [RemoteBrowseItem] = [],
        songs: [RemoteBrowseItem] = [],
        albums: [RemoteBrowseItem] = [],
        artists: [RemoteBrowseItem] = [],
        playlists: [RemoteBrowseItem] = [],
        continuation: String? = nil
    ) {
        self.top = top
        self.songs = songs
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        self.continuation = continuation
    }

    private enum CodingKeys: String, CodingKey {
        case top, songs, albums, artists, playlists, continuation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        top = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .top) ?? []
        songs = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .songs) ?? []
        albums = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .albums) ?? []
        artists = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .artists) ?? []
        playlists = try container.decodeIfPresent([RemoteBrowseItem].self, forKey: .playlists) ?? []
        continuation = try container.decodeIfPresent(String.self, forKey: .continuation)
    }

    var isEmpty: Bool {
        top.isEmpty && songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty
    }
}

/// Search categories used by the phone (Go `model.SearchKind`, with the
/// track category named `tracks` for the UI and sent as `"songs"`).
enum RemoteSearchKind: String, CaseIterable, Identifiable, Sendable {
    case all = "all"
    case tracks = "songs"
    case albums = "albums"
    case artists = "artists"
    case playlists = "playlists"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .tracks: return "Tracks"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .playlists: return "Playlists"
        }
    }
}

/// Observable search state: tracks for `.tracks`, cards for album/artist/
/// playlist kinds, and the mixed shape for `.all`.
struct RemoteSearchResults: Equatable, Sendable {
    var query: String
    var kind: RemoteSearchKind
    var tracks: [RemoteTrack]
    var cards: [RemoteBrowseItem]
    var all: RemoteSearchAll?

    init(
        query: String = "",
        kind: RemoteSearchKind = .tracks,
        tracks: [RemoteTrack] = [],
        cards: [RemoteBrowseItem] = [],
        all: RemoteSearchAll? = nil
    ) {
        self.query = query
        self.kind = kind
        self.tracks = tracks
        self.cards = cards
        self.all = all
    }

    var isEmpty: Bool {
        tracks.isEmpty && cards.isEmpty && (all?.isEmpty ?? true)
    }
}

// MARK: - Lyrics

/// Go `model.LyricsWord`.
struct RemoteLyricsWord: Decodable, Equatable, Sendable {
    let text: String
    let startMS: UInt64
    let endMS: UInt64

    private enum CodingKeys: String, CodingKey {
        case text
        case startMS = "start_ms"
        case endMS = "end_ms"
    }

    init(text: String, startMS: UInt64 = 0, endMS: UInt64 = 0) {
        self.text = text
        self.startMS = startMS
        self.endMS = endMS
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        startMS = try container.decodeIfPresent(UInt64.self, forKey: .startMS) ?? 0
        endMS = try container.decodeIfPresent(UInt64.self, forKey: .endMS) ?? 0
    }
}

/// Go `model.LyricsLine`.
struct RemoteLyricsLine: Decodable, Equatable, Sendable {
    let timeMS: UInt64?
    let endTimeMS: UInt64?
    let text: String
    let words: [RemoteLyricsWord]?
    let translation: String?
    let romanized: String?

    private enum CodingKeys: String, CodingKey {
        case timeMS = "time_ms"
        case endTimeMS = "end_time_ms"
        case text, words, translation, romanized
    }

    init(
        timeMS: UInt64? = nil,
        endTimeMS: UInt64? = nil,
        text: String,
        words: [RemoteLyricsWord]? = nil,
        translation: String? = nil,
        romanized: String? = nil
    ) {
        self.timeMS = timeMS
        self.endTimeMS = endTimeMS
        self.text = text
        self.words = words
        self.translation = translation
        self.romanized = romanized
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timeMS = try container.decodeIfPresent(UInt64.self, forKey: .timeMS)
        endTimeMS = try container.decodeIfPresent(UInt64.self, forKey: .endTimeMS)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        words = try container.decodeIfPresent([RemoteLyricsWord].self, forKey: .words)
        translation = try container.decodeIfPresent(String.self, forKey: .translation)
        romanized = try container.decodeIfPresent(String.self, forKey: .romanized)
    }
}

/// Go `model.Lyrics`.
struct RemoteLyrics: Decodable, Equatable, Sendable {
    let source: String
    let synced: Bool
    let instrumental: Bool
    let lines: [RemoteLyricsLine]

    init(
        source: String = "",
        synced: Bool = false,
        instrumental: Bool = false,
        lines: [RemoteLyricsLine] = []
    ) {
        self.source = source
        self.synced = synced
        self.instrumental = instrumental
        self.lines = lines
    }

    private enum CodingKeys: String, CodingKey {
        case source, synced, instrumental, lines
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        synced = try container.decodeIfPresent(Bool.self, forKey: .synced) ?? false
        instrumental = try container.decodeIfPresent(Bool.self, forKey: .instrumental) ?? false
        lines = try container.decodeIfPresent([RemoteLyricsLine].self, forKey: .lines) ?? []
    }
}

// MARK: - Snapshot and provider

/// Go `protocol.ProviderResult` (`{"provider":"youtube"}`).
struct RemoteProviderResult: Decodable, Equatable, Sendable {
    let provider: ProviderID

    private enum CodingKeys: String, CodingKey {
        case provider
    }

    init(provider: ProviderID) {
        self.provider = provider
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent(String.self, forKey: .provider) ?? "youtube"
        provider = ProviderID(rawValue: raw) ?? .youtube
    }
}

/// Subset of Go `protocol.Snapshot` the phone needs: playback, queue,
/// provider and the renderer-visible settings map.
struct RemoteSnapshot: Decodable, Equatable, Sendable {
    let playback: RemotePlaybackSnapshot
    let queue: RemoteQueueSnapshot
    let provider: ProviderID
    let settings: [String: String]

    init(
        playback: RemotePlaybackSnapshot = RemotePlaybackSnapshot(),
        queue: RemoteQueueSnapshot = RemoteQueueSnapshot(),
        provider: ProviderID = .youtube,
        settings: [String: String] = [:]
    ) {
        self.playback = playback
        self.queue = queue
        self.provider = provider
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case playback, queue, provider, settings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        playback = try container.decodeIfPresent(RemotePlaybackSnapshot.self, forKey: .playback) ?? RemotePlaybackSnapshot()
        queue = try container.decodeIfPresent(RemoteQueueSnapshot.self, forKey: .queue) ?? RemoteQueueSnapshot()
        let providerRaw = try container.decodeIfPresent(String.self, forKey: .provider) ?? "youtube"
        provider = ProviderID(rawValue: providerRaw) ?? .youtube
        settings = try container.decodeIfPresent([String: String].self, forKey: .settings) ?? [:]
    }
}

// MARK: - Display now-playing model

/// Flattened now-playing state for the remote UI.
struct RemoteNowPlaying: Equatable, Sendable {
    let videoID: String
    let title: String
    let artist: String
    let artists: [String]
    let album: String?
    let artworkURL: URL?
    let thumbnail: String?
    let duration: Double
    let source: ProviderID
    let isUpload: Bool
    let rating: RemoteRating?

    init(track: RemotePlaybackTrack, album: String? = nil) {
        self.videoID = track.videoID
        self.title = track.displayTitle
        self.artists = track.artistsList
        self.artist = track.displayArtists
        if let album, !album.isEmpty {
            self.album = album
        } else {
            self.album = nil
        }
        self.artworkURL = track.artworkURL
        self.thumbnail = track.thumbnail
        self.duration = track.durationSeconds
        self.source = track.source
        self.isUpload = track.isUpload
        self.rating = track.ratingValue
    }

    init(track: RemoteTrack) {
        self.videoID = track.videoID
        self.title = track.displayTitle
        self.artists = track.artistsList
        self.artist = track.displayArtists
        if let album = track.album, !album.isEmpty {
            self.album = album
        } else {
            self.album = nil
        }
        self.artworkURL = track.artworkURL
        self.thumbnail = track.thumbnail
        self.duration = track.durationSeconds
        self.source = track.source
        self.isUpload = track.isUpload
        self.rating = track.ratingValue
    }

    var displayTitle: String { title }
    var displayArtist: String { artist }
    var displayAlbum: String? { album }
}

// MARK: - Events

enum RemotePlaybackState: String, Sendable {
    case playing
    case paused

    var isPlaying: Bool { self == .playing }
}

/// Decoded daemon events applied to the controller's observable state.
enum RemoteEvent: Equatable, Sendable {
    case position(Double)
    case duration(Double)
    case playbackState(RemotePlaybackState)
    case nowPlaying(RemotePlaybackTrack?)
    case queueChanged(RemoteQueueSnapshot)
    case queueIndex(RemoteQueueIndex)
    case volume(Int)
    case stopAfterCurrent(Bool)
    case providerChanged(ProviderID)
    case libraryChanged(String)
    case unknown(name: String, data: JSONValue)

    static func decode(_ wire: RemoteWireEvent) -> RemoteEvent {
        switch wire.event {
        case "position":
            return .position(wire.data["position"]?.doubleValue ?? 0)
        case "duration":
            return .duration(wire.data["duration"]?.doubleValue ?? 0)
        case "playback-state":
            let raw = wire.data.stringValue ?? "paused"
            return .playbackState(RemotePlaybackState(rawValue: raw) ?? .paused)
        case "now-playing":
            if wire.data.isNull {
                return .nowPlaying(nil)
            }
            if let track = try? wire.data.decode(RemotePlaybackTrack.self) {
                return .nowPlaying(track)
            }
            return .nowPlaying(nil)
        case "queue-changed":
            if let snapshot = try? wire.data.decode(RemoteQueueSnapshot.self) {
                return .queueChanged(snapshot)
            }
            return .unknown(name: wire.event, data: wire.data)
        case "queue-index":
            if let index = try? wire.data.decode(RemoteQueueIndex.self) {
                return .queueIndex(index)
            }
            return .unknown(name: wire.event, data: wire.data)
        case "volume":
            return .volume(wire.data.intValue ?? 0)
        case "stop-after-current":
            return .stopAfterCurrent(wire.data.boolValue ?? false)
        case "provider-changed":
            let raw = wire.data["provider"]?.stringValue ?? "youtube"
            return .providerChanged(ProviderID(rawValue: raw) ?? .youtube)
        case "library-changed":
            return .libraryChanged(wire.data["id"]?.stringValue ?? "")
        default:
            return .unknown(name: wire.event, data: wire.data)
        }
    }
}
