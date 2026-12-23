import Foundation

/// Type-erased RNG storage so `QueueEngine` stays a `Sendable` value type while
/// accepting an injected `RandomNumberGenerator` (seeded in tests). The box is
/// only ever touched from the engine's mutating methods; copies of an engine
/// share the generator stream.
private final class QueueRandomBox: @unchecked Sendable {
    private var generator: any RandomNumberGenerator

    init(_ generator: any RandomNumberGenerator) {
        self.generator = generator
    }

    func next() -> UInt64 {
        generator.next()
    }
}

/// Pure queue semantics: ordering, shuffle/unshuffle, repeat, stop-after-current,
/// manual insertion, removal/move and persisted-state restore. No AVFoundation
/// and no I/O; `PlaybackController` owns the player and persistence.
struct QueueEngine: Sendable {

    // MARK: - State

    private(set) var entries: [QueueEntry]
    private(set) var currentIndex: Int?
    private(set) var shuffle: Bool
    private(set) var shuffleOriginalIDs: [UUID]?
    private(set) var repeatMode: RepeatMode
    private(set) var stopAfterCurrent: Bool

    /// Maximum number of tracks one `appendAutoplay(_:)` call may add.
    static let maxAutoplayAppend = 20

    private let random: QueueRandomBox

    // MARK: - Init

    init(rng: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
        self.entries = []
        self.currentIndex = nil
        self.shuffle = false
        self.shuffleOriginalIDs = nil
        self.repeatMode = .off
        self.stopAfterCurrent = false
        self.random = QueueRandomBox(rng)
    }

    // MARK: - Derived values

    var current: QueueEntry? {
        guard let index = validCurrentIndex else { return nil }
        return entries[index]
    }

    var currentTrack: Track? { current?.track }

    var isEmpty: Bool { entries.isEmpty }

    private var validCurrentIndex: Int? {
        guard let index = currentIndex, entries.indices.contains(index) else { return nil }
        return index
    }

    // MARK: - Context

    /// Replaces the queue with a new context.
    ///
    /// When shuffle is enabled, the selected track stays current at index 0 and
    /// every other context entry is shuffled behind it. The unshuffled context
    /// order is recorded in `shuffleOriginalIDs` so `toggleShuffle()` restores
    /// the exact original order with the selected track current again.
    mutating func setContext(tracks: [Track], startingAt index: Int = 0) {
        stopAfterCurrent = false
        guard !tracks.isEmpty else {
            entries = []
            currentIndex = nil
            shuffleOriginalIDs = shuffle ? [] : nil
            return
        }
        let clamped = min(max(index, 0), tracks.count - 1)
        let contextEntries = tracks.map { QueueEntry(track: $0, origin: .context) }
        if shuffle {
            let selected = contextEntries[clamped]
            var rest = contextEntries
            rest.remove(at: clamped)
            entries = [selected] + shuffledEntries(rest)
            currentIndex = 0
            shuffleOriginalIDs = contextEntries.map(\.entryID)
        } else {
            entries = contextEntries
            currentIndex = clamped
            shuffleOriginalIDs = nil
        }
    }

    // MARK: - Navigation resolution

    /// Index `next()` should move to. Manual next moves to the following row
    /// and wraps to the start only with repeat-all; at the end with repeat-off
    /// or repeat-one it returns `nil` (the caller pauses or no-ops).
    /// Completion advance (non-manual) repeats the current row on repeat-one.
    func nextIndex(manual: Bool) -> Int? {
        guard !entries.isEmpty, let cur = validCurrentIndex else { return nil }
        if !manual && repeatMode == .one {
            return cur
        }
        if cur + 1 < entries.count {
            return cur + 1
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    /// Index that will follow the current row on natural completion, ignoring
    /// `stopAfterCurrent`. `nil` when there is nothing distinct to preload
    /// (end of queue with repeat off, or repeat-one which loops the same item).
    func upcomingIndex() -> Int? {
        guard !entries.isEmpty, let cur = validCurrentIndex else { return nil }
        if repeatMode == .one { return nil }
        if cur + 1 < entries.count { return cur + 1 }
        if repeatMode == .all { return 0 }
        return nil
    }

    /// Index `previous()` moves to. Wraps to the last row only with repeat-all;
    /// at the start otherwise returns `nil` (the caller seeks to zero).
    func previousIndex() -> Int? {
        guard !entries.isEmpty, let cur = validCurrentIndex else { return nil }
        if cur - 1 >= 0 { return cur - 1 }
        if repeatMode == .all { return entries.count - 1 }
        return nil
    }

    /// Resolves the end of the current track. `stopAfterCurrent` is a one-shot
    /// stop: it is cleared and `nil` is returned so playback pauses at the end
    /// of the current row. Otherwise this is the natural-completion next index.
    mutating func advanceForCompletion() -> Int? {
        if stopAfterCurrent {
            stopAfterCurrent = false
            return nil
        }
        return nextIndex(manual: false)
    }

    // MARK: - Selection

    /// Makes the entry at `index` current. Returns false for an invalid index.
    @discardableResult
    mutating func playEntry(at index: Int) -> Bool {
        guard entries.indices.contains(index) else { return false }
        currentIndex = index
        return true
    }

    // MARK: - Manual insertion

    /// Inserts a track after the current entry and after any existing
    /// `.playNext` block, so repeated play-next calls play FIFO. If the queue
    /// was empty the inserted entry becomes current (index 0) without playing.
    mutating func playNext(_ track: Track) {
        let entry = QueueEntry(track: track, origin: .playNext)
        guard !entries.isEmpty else {
            entries = [entry]
            currentIndex = 0
            shuffleOriginalIDs = shuffle ? [entry.entryID] : nil
            return
        }
        let cur = validCurrentIndex ?? (entries.count - 1)
        if currentIndex == nil {
            currentIndex = cur
        }
        let currentID = entries[cur].entryID
        var insertAt = cur + 1
        while insertAt < entries.count && entries[insertAt].origin == .playNext {
            insertAt += 1
        }
        entries.insert(entry, at: insertAt)
        if shuffle {
            var ids: [UUID]
            if let existing = shuffleOriginalIDs {
                ids = existing
            } else {
                ids = entries.filter { $0.entryID != entry.entryID }.map(\.entryID)
            }
            if let pos = ids.firstIndex(of: currentID) {
                var origAt = pos + 1
                while origAt < ids.count,
                      let existingEntry = entries.first(where: { $0.entryID == ids[origAt] }),
                      existingEntry.origin == .playNext {
                    origAt += 1
                }
                ids.insert(entry.entryID, at: min(origAt, ids.count))
            } else {
                ids.append(entry.entryID)
            }
            shuffleOriginalIDs = ids
        }
    }

    /// Appends a track to the end of the queue. If the queue was empty the
    /// appended entry becomes current (index 0) without playing.
    mutating func addToQueue(_ track: Track) {
        let entry = QueueEntry(track: track, origin: .addToQueue)
        entries.append(entry)
        if currentIndex == nil {
            currentIndex = 0
        }
        if shuffle {
            if var ids = shuffleOriginalIDs {
                ids.append(entry.entryID)
                shuffleOriginalIDs = ids
            } else {
                shuffleOriginalIDs = entries.map(\.entryID)
            }
        }
    }

    /// Appends up to 20 tracks that are not already in the queue (deduped by
    /// `Track.id`, including duplicates inside `tracks`). New rows use origin
    /// `.autoplay`. When shuffle is active the new entry ids are also appended
    /// to `shuffleOriginalIDs` so unshuffling keeps them. Returns the number of
    /// rows actually added.
    @discardableResult
    mutating func appendAutoplay(_ tracks: [Track]) -> Int {
        guard !tracks.isEmpty else { return 0 }
        var seen = Set(entries.map { $0.track.id })
        var added: [QueueEntry] = []
        for track in tracks {
            guard added.count < Self.maxAutoplayAppend else { break }
            guard seen.insert(track.id).inserted else { continue }
            added.append(QueueEntry(track: track, origin: .autoplay))
        }
        guard !added.isEmpty else { return 0 }
        entries.append(contentsOf: added)
        if currentIndex == nil {
            currentIndex = 0
        }
        if var ids = shuffleOriginalIDs {
            ids.append(contentsOf: added.map(\.entryID))
            shuffleOriginalIDs = ids
        }
        return added.count
    }

    // MARK: - Removal and reordering

    /// Removes the row at `index`. Removing a row before the current one shifts
    /// `currentIndex` down; removing the current row selects the row that took
    /// its place (the next one) or clamps to the new last row, or `nil` when the
    /// queue becomes empty.
    @discardableResult
    mutating func remove(at index: Int) -> QueueEntry? {
        guard entries.indices.contains(index) else { return nil }
        let removed = entries.remove(at: index)
        if var ids = shuffleOriginalIDs {
            ids.removeAll { $0 == removed.entryID }
            shuffleOriginalIDs = ids
        }
        if entries.isEmpty {
            currentIndex = nil
            stopAfterCurrent = false
            return removed
        }
        if let cur = currentIndex {
            if index < cur {
                currentIndex = cur - 1
            } else if index == cur {
                currentIndex = min(cur, entries.count - 1)
            }
        } else {
            currentIndex = 0
        }
        return removed
    }

    /// Moves the row at `from` to `to`, keeping the same entry current even
    /// when the current row itself is moved. Returns false for invalid indices.
    /// `shuffleOriginalIDs` is intentionally untouched: unshuffle restores the
    /// pre-shuffle original order, not the post-move order.
    @discardableResult
    mutating func move(from: Int, to: Int) -> Bool {
        guard entries.indices.contains(from), entries.indices.contains(to), from != to else {
            return false
        }
        let currentID = validCurrentIndex.map { entries[$0].entryID }
        let entry = entries.remove(at: from)
        let target = min(max(to, 0), entries.count)
        entries.insert(entry, at: target)
        if let currentID {
            currentIndex = entries.firstIndex(where: { $0.entryID == currentID }) ?? currentIndex
        } else if currentIndex == nil {
            currentIndex = 0
        }
        return true
    }

    // MARK: - Shuffle

    /// Toggles shuffle. Enabling records the exact current order of entry IDs
    /// and shuffles only the rows after the current one (the current entry
    /// stays current at the same index). Disabling restores the recorded
    /// original order and keeps the current entry current wherever it lands.
    mutating func toggleShuffle() {
        if shuffle {
            unshuffle()
            return
        }
        shuffle = true
        shuffleOriginalIDs = entries.map(\.entryID)
        guard let cur = validCurrentIndex, cur + 1 < entries.count else { return }
        let tail = Array(entries[(cur + 1)...])
        entries.replaceSubrange((cur + 1)..., with: shuffledEntries(tail))
    }

    private mutating func unshuffle() {
        let currentID = validCurrentIndex.map { entries[$0].entryID }
        let byID = Dictionary(entries.map { ($0.entryID, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [QueueEntry] = []
        var seen = Set<UUID>()
        if let ids = shuffleOriginalIDs {
            for id in ids {
                if let entry = byID[id], !seen.contains(id) {
                    ordered.append(entry)
                    seen.insert(id)
                }
            }
        }
        for entry in entries where !seen.contains(entry.entryID) {
            ordered.append(entry)
            seen.insert(entry.entryID)
        }
        entries = ordered
        shuffle = false
        shuffleOriginalIDs = nil
        if entries.isEmpty {
            currentIndex = nil
        } else if let currentID, let index = ordered.firstIndex(where: { $0.entryID == currentID }) {
            currentIndex = index
        } else {
            currentIndex = min(max(currentIndex ?? 0, 0), entries.count - 1)
        }
    }

    // MARK: - Repeat / stop after current

    /// Sets repeat. Repeat-one disarms a pending stop-after-current.
    mutating func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        if mode == .one {
            stopAfterCurrent = false
        }
    }

    /// Arms or disarms the one-shot end-of-track stop. Arming disarms repeat-one.
    mutating func setStopAfterCurrent(_ enabled: Bool) {
        stopAfterCurrent = enabled
        if enabled && repeatMode == .one {
            repeatMode = .off
        }
    }

    mutating func toggleStopAfterCurrent() {
        setStopAfterCurrent(!stopAfterCurrent)
    }

    // MARK: - Persistence

    func makeState() -> QueueState {
        QueueState(
            version: QueueState.currentVersion,
            entries: entries,
            currentIndex: currentIndex,
            shuffle: shuffle,
            shuffleOriginalIDs: shuffleOriginalIDs,
            repeatMode: repeatMode,
            stopAfterCurrent: stopAfterCurrent
        )
    }

    func encodedState() throws -> Data {
        try JSONEncoder().encode(makeState())
    }

    static func decodeState(from data: Data) throws -> QueueState {
        try JSONDecoder().decode(QueueState.self, from: data)
    }

    /// Restores a persisted state, dropping entries for which `shouldDrop`
    /// returns true (e.g. missing local files or unsupported providers).
    ///
    /// - If the current entry survives, it stays current at its new index.
    /// - If the current entry is dropped, the surviving entry that shifted into
    ///   its slot (the next one) is selected, clamped to the last survivor.
    /// - Out-of-range or missing current indices are clamped.
    /// - Shuffle IDs are filtered to surviving entries (duplicates removed) and
    ///   any surviving entry missing from the recorded order is appended.
    /// - Repeat-one and stop-after-current cannot both be armed; stop wins off.
    mutating func restore(state: QueueState, dropping shouldDrop: (QueueEntry) -> Bool = { _ in false }) {
        let original = state.entries
        let flags = original.map(shouldDrop)

        let requestedCurrent: Int?
        if original.isEmpty {
            requestedCurrent = nil
        } else if let raw = state.currentIndex {
            requestedCurrent = min(max(raw, 0), original.count - 1)
        } else {
            requestedCurrent = 0
        }
        let requestedCurrentID: UUID? = requestedCurrent.map { original[$0].entryID }
        var keptBeforeCurrent = 0
        if let cur = requestedCurrent {
            for i in 0..<cur where !flags[i] {
                keptBeforeCurrent += 1
            }
        }

        var kept: [QueueEntry] = []
        kept.reserveCapacity(original.count)
        for (index, entry) in original.enumerated() where !flags[index] {
            kept.append(entry)
        }
        entries = kept

        if kept.isEmpty {
            currentIndex = nil
        } else if let currentID = requestedCurrentID,
                  let index = kept.firstIndex(where: { $0.entryID == currentID }) {
            currentIndex = index
        } else if requestedCurrent != nil {
            currentIndex = min(keptBeforeCurrent, kept.count - 1)
        } else {
            currentIndex = 0
        }

        repeatMode = state.repeatMode
        stopAfterCurrent = state.stopAfterCurrent
        if repeatMode == .one && stopAfterCurrent {
            stopAfterCurrent = false
        }

        shuffle = state.shuffle
        if shuffle {
            let keptIDs = kept.map(\.entryID)
            let keptSet = Set(keptIDs)
            var fixed: [UUID] = []
            var seen = Set<UUID>()
            if let originalIDs = state.shuffleOriginalIDs {
                for id in originalIDs where keptSet.contains(id) && !seen.contains(id) {
                    fixed.append(id)
                    seen.insert(id)
                }
            }
            for id in keptIDs where !seen.contains(id) {
                fixed.append(id)
                seen.insert(id)
            }
            shuffleOriginalIDs = fixed
        } else {
            shuffleOriginalIDs = nil
        }
    }

    mutating func restore(stateJSON data: Data, dropping: (QueueEntry) -> Bool = { _ in false }) throws {
        let state = try Self.decodeState(from: data)
        restore(state: state, dropping: dropping)
    }

    // MARK: - Random helper

    private func shuffledEntries(_ input: [QueueEntry]) -> [QueueEntry] {
        var result = input
        guard result.count > 1 else { return result }
        for i in stride(from: result.count - 1, through: 1, by: -1) {
            let j = Int(random.next() % UInt64(i + 1))
            result.swapAt(i, j)
        }
        return result
    }
}
