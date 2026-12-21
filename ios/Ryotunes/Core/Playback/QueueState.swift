import Foundation

/// Repeat behaviour for queue completion and manual navigation.
/// Contract type (see ios/ARCHITECTURE.md, Core/Playback).
enum RepeatMode: String, Codable, Sendable {
    case off
    case all
    case one
}

/// Where a queue row came from.
/// Contract type (see ios/ARCHITECTURE.md, Core/Playback).
enum QueueOrigin: String, Codable, Sendable {
    case context
    case playNext
    case addToQueue
    case autoplay
}

/// One row in the playback queue. `entryID` is stable across reorders and
/// shuffles so the current row can be tracked by identity, not by index.
struct QueueEntry: Identifiable, Codable, Hashable, Sendable {
    let entryID: UUID
    var track: Track
    var origin: QueueOrigin

    var id: UUID { entryID }

    init(entryID: UUID = UUID(), track: Track, origin: QueueOrigin = .context) {
        self.entryID = entryID
        self.track = track
        self.origin = origin
    }
}

/// Persisted queue snapshot (`queue_json`). JSON keys follow the persistence
/// contract: `{version, entries, currentIndex, shuffle, shuffleOriginalIDs?,
/// repeat, stopAfterCurrent}`. `repeatMode` is encoded under the key `repeat`.
struct QueueState: Codable, Hashable, Sendable {
    static let currentVersion = 1

    var version: Int
    var entries: [QueueEntry]
    var currentIndex: Int?
    var shuffle: Bool
    var shuffleOriginalIDs: [UUID]?
    var repeatMode: RepeatMode
    var stopAfterCurrent: Bool

    init(
        version: Int = QueueState.currentVersion,
        entries: [QueueEntry] = [],
        currentIndex: Int? = nil,
        shuffle: Bool = false,
        shuffleOriginalIDs: [UUID]? = nil,
        repeatMode: RepeatMode = .off,
        stopAfterCurrent: Bool = false
    ) {
        self.version = version
        self.entries = entries
        self.currentIndex = currentIndex
        self.shuffle = shuffle
        self.shuffleOriginalIDs = shuffleOriginalIDs
        self.repeatMode = repeatMode
        self.stopAfterCurrent = stopAfterCurrent
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case entries
        case currentIndex
        case shuffle
        case shuffleOriginalIDs
        case repeatMode = "repeat"
        case stopAfterCurrent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? QueueState.currentVersion
        entries = try container.decodeIfPresent([QueueEntry].self, forKey: .entries) ?? []
        currentIndex = try container.decodeIfPresent(Int.self, forKey: .currentIndex)
        shuffle = try container.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        shuffleOriginalIDs = try container.decodeIfPresent([UUID].self, forKey: .shuffleOriginalIDs)
        repeatMode = try container.decodeIfPresent(RepeatMode.self, forKey: .repeatMode) ?? .off
        stopAfterCurrent = try container.decodeIfPresent(Bool.self, forKey: .stopAfterCurrent) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(entries, forKey: .entries)
        try container.encodeIfPresent(currentIndex, forKey: .currentIndex)
        try container.encode(shuffle, forKey: .shuffle)
        try container.encodeIfPresent(shuffleOriginalIDs, forKey: .shuffleOriginalIDs)
        try container.encode(repeatMode, forKey: .repeatMode)
        try container.encode(stopAfterCurrent, forKey: .stopAfterCurrent)
    }
}
