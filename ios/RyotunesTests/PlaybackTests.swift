import XCTest
@testable import Ryotunes

/// Pure `QueueEngine` semantics tests. No PlaybackController, AVFoundation or
/// database is instantiated here; these run on the simulator without audio.
final class PlaybackTests: XCTestCase {

    // MARK: - Helpers

    /// SplitMix64 generator so shuffle tests are deterministic across runs.
    private struct SeededGenerator: RandomNumberGenerator {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed &+ 0x9E37_79B9_7F4A_7C15
        }

        mutating func next() -> UInt64 {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private func makeTrack(_ name: String) -> Track {
        Track(
            id: "LOCAL:\(name).mp3",
            title: name,
            artists: ["Artist"],
            album: "Album",
            duration: 180,
            source: .local,
            localPath: "\(name).mp3"
        )
    }

    private func makeTracks(_ names: [String]) -> [Track] {
        names.map { makeTrack($0) }
    }

    private func titles(_ engine: QueueEngine) -> [String] {
        engine.entries.map(\.track.title)
    }

    private func entryIDs(_ engine: QueueEngine) -> [UUID] {
        engine.entries.map(\.entryID)
    }

    // MARK: - Context and navigation

    func testSetContextStartsAtClampedIndexAndResolvesNextPrevious() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 1))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 1)

        XCTAssertEqual(titles(engine), ["a", "b", "c"])
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertEqual(engine.current?.track.title, "b")
        XCTAssertEqual(engine.nextIndex(manual: true), 2)
        XCTAssertEqual(engine.nextIndex(manual: false), 2)
        XCTAssertEqual(engine.previousIndex(), 0)

        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 99)
        XCTAssertEqual(engine.currentIndex, 2)
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: -4)
        XCTAssertEqual(engine.currentIndex, 0)

        engine.setContext(tracks: [], startingAt: 0)
        XCTAssertTrue(engine.entries.isEmpty)
        XCTAssertNil(engine.currentIndex)
        XCTAssertNil(engine.current)
        XCTAssertNil(engine.nextIndex(manual: true))
        XCTAssertNil(engine.previousIndex())
    }

    func testPlayEntrySelectsValidRowOnly() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 13))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 0)

        XCTAssertTrue(engine.playEntry(at: 2))
        XCTAssertEqual(engine.currentIndex, 2)
        XCTAssertEqual(engine.current?.track.title, "c")

        XCTAssertFalse(engine.playEntry(at: 3))
        XCTAssertFalse(engine.playEntry(at: -1))
        XCTAssertEqual(engine.currentIndex, 2)
    }

    // MARK: - Repeat modes

    func testRepeatOffStopsAtBothEnds() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 2))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 2)
        XCTAssertEqual(engine.repeatMode, .off)

        XCTAssertNil(engine.nextIndex(manual: true))
        XCTAssertNil(engine.nextIndex(manual: false))
        XCTAssertNil(engine.advanceForCompletion())
        XCTAssertEqual(engine.previousIndex(), 1)

        engine.playEntry(at: 0)
        XCTAssertNil(engine.previousIndex())
        XCTAssertEqual(engine.nextIndex(manual: true), 1)
    }

    func testRepeatAllWrapsBothDirections() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 3))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 2)
        engine.setRepeatMode(.all)

        XCTAssertEqual(engine.nextIndex(manual: false), 0)
        XCTAssertEqual(engine.nextIndex(manual: true), 0)
        XCTAssertEqual(engine.advanceForCompletion(), 0)
        XCTAssertEqual(engine.upcomingIndex(), 0)

        engine.playEntry(at: 0)
        XCTAssertEqual(engine.previousIndex(), 2)
        XCTAssertEqual(engine.nextIndex(manual: true), 1)
    }

    func testRepeatOneRepeatsOnCompletionButManualNextMovesWithoutWrapping() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 4))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 1)
        engine.setRepeatMode(.one)

        // Natural completion loops the current row; nothing distinct to preload.
        XCTAssertEqual(engine.nextIndex(manual: false), 1)
        XCTAssertEqual(engine.advanceForCompletion(), 1)
        XCTAssertNil(engine.upcomingIndex())

        // Manual next still moves forward inside the queue.
        XCTAssertEqual(engine.nextIndex(manual: true), 2)

        // At the end repeat-one repeats on completion but manual next does not wrap.
        engine.playEntry(at: 2)
        XCTAssertEqual(engine.nextIndex(manual: false), 2)
        XCTAssertNil(engine.nextIndex(manual: true))
        XCTAssertEqual(engine.advanceForCompletion(), 2)
    }

    // MARK: - Stop after current

    func testStopAfterCurrentDisarmsRepeatOneAndStopsOnce() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 5))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 0)
        engine.setRepeatMode(.one)

        engine.toggleStopAfterCurrent()
        XCTAssertTrue(engine.stopAfterCurrent)
        XCTAssertEqual(engine.repeatMode, .off)

        // The next completion consumes the flag and stops (nil) without advancing.
        XCTAssertNil(engine.advanceForCompletion())
        XCTAssertFalse(engine.stopAfterCurrent)
        XCTAssertEqual(engine.currentIndex, 0)

        // A second completion advances normally.
        XCTAssertEqual(engine.advanceForCompletion(), 1)
        XCTAssertEqual(engine.nextIndex(manual: false), 1)

        // Arming repeat-one disarms stop-after-current.
        engine.toggleStopAfterCurrent()
        XCTAssertTrue(engine.stopAfterCurrent)
        engine.setRepeatMode(.one)
        XCTAssertFalse(engine.stopAfterCurrent)
        XCTAssertEqual(engine.repeatMode, .one)
    }

    func testStopAfterCurrentKeepsRepeatAllArmed() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 51))
        engine.setContext(tracks: makeTracks(["a", "b"]), startingAt: 0)
        engine.setRepeatMode(.all)
        engine.setStopAfterCurrent(true)
        XCTAssertEqual(engine.repeatMode, .all)
        XCTAssertTrue(engine.stopAfterCurrent)
        XCTAssertNil(engine.advanceForCompletion())
        XCTAssertFalse(engine.stopAfterCurrent)
        XCTAssertEqual(engine.nextIndex(manual: false), 1)
    }

    // MARK: - Shuffle

    func testShufflePreservesEntriesAndCurrentThenUnshuffleRestoresOriginalOrder() {
        let tracks = makeTracks(["a", "b", "c", "d", "e", "f", "g", "h"])
        var engine = QueueEngine(rng: SeededGenerator(seed: 42))
        engine.setContext(tracks: tracks, startingAt: 0)

        let originalIDs = entryIDs(engine)
        let originalTitles = titles(engine)
        let currentID = engine.current?.entryID

        engine.toggleShuffle()
        XCTAssertTrue(engine.shuffle)
        XCTAssertEqual(engine.shuffleOriginalIDs ?? [], originalIDs)
        XCTAssertEqual(engine.entries.count, tracks.count)
        XCTAssertEqual(Set(entryIDs(engine)), Set(originalIDs))
        XCTAssertEqual(engine.current?.entryID, currentID)
        XCTAssertEqual(engine.currentIndex, 0)
        XCTAssertEqual(titles(engine).sorted(), originalTitles.sorted())
        XCTAssertNotEqual(titles(engine), originalTitles)
        XCTAssertEqual(titles(engine).first, "a")

        // Move current to another shuffled row, then unshuffle: original order
        // returns and that same entry stays current at its original index.
        let movedID = entryIDs(engine)[3]
        engine.playEntry(at: 3)
        engine.toggleShuffle()

        XCTAssertFalse(engine.shuffle)
        XCTAssertNil(engine.shuffleOriginalIDs)
        XCTAssertEqual(entryIDs(engine), originalIDs)
        XCTAssertEqual(titles(engine), originalTitles)
        XCTAssertEqual(engine.current?.entryID, movedID)
        XCTAssertEqual(engine.currentIndex, originalIDs.firstIndex(of: movedID))
    }

    func testShuffleIsDeterministicForSameSeed() {
        let tracks = makeTracks(["a", "b", "c", "d", "e", "f"])
        var first = QueueEngine(rng: SeededGenerator(seed: 7))
        var second = QueueEngine(rng: SeededGenerator(seed: 7))
        first.setContext(tracks: tracks, startingAt: 0)
        second.setContext(tracks: tracks, startingAt: 0)

        first.toggleShuffle()
        second.toggleShuffle()
        XCTAssertEqual(titles(first), titles(second))
        XCTAssertEqual(titles(first), ["a", "c", "e", "b", "d", "f"])
    }

    func testSetContextWhileShuffledKeepsSelectedFirstAndShufflesRest() {
        let tracks = makeTracks(["a", "b", "c", "d", "e", "f"])
        var engine = QueueEngine(rng: SeededGenerator(seed: 11))
        engine.toggleShuffle()
        XCTAssertTrue(engine.shuffle)

        engine.setContext(tracks: tracks, startingAt: 2)

        XCTAssertEqual(engine.currentIndex, 0)
        XCTAssertEqual(engine.current?.track.title, "c")
        XCTAssertEqual(engine.entries.count, 6)
        XCTAssertEqual(Set(titles(engine)), Set(["a", "b", "c", "d", "e", "f"]))

        let originalIDs = engine.shuffleOriginalIDs ?? []
        XCTAssertEqual(originalIDs.count, 6)
        // The selected entry was third in the original context.
        XCTAssertEqual(originalIDs[2], engine.entries[0].entryID)
        let byID = Dictionary(uniqueKeysWithValues: engine.entries.map { ($0.entryID, $0.track.title) })
        XCTAssertEqual(originalIDs.map { byID[$0] }, ["a", "b", "c", "d", "e", "f"])

        // Unshuffle restores the context order with the selected track current.
        engine.toggleShuffle()
        XCTAssertEqual(titles(engine), ["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(engine.currentIndex, 2)
        XCTAssertEqual(engine.current?.track.title, "c")
        XCTAssertNil(engine.shuffleOriginalIDs)
    }

    func testShuffleRecordsManualInsertsForUnshuffle() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 23))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 0)
        engine.toggleShuffle()
        engine.playNext(makeTrack("x"))
        engine.addToQueue(makeTrack("y"))

        XCTAssertEqual(engine.entries.count, 5)
        XCTAssertEqual(engine.current?.track.title, "a")
        XCTAssertEqual(engine.entries[1].track.title, "x")
        XCTAssertEqual(engine.entries.last?.track.title, "y")

        let byID = Dictionary(uniqueKeysWithValues: engine.entries.map { ($0.entryID, $0.track.title) })
        let originalTitles = (engine.shuffleOriginalIDs ?? []).map { byID[$0] ?? "?" }
        XCTAssertEqual(originalTitles, ["a", "x", "b", "c", "y"])

        engine.toggleShuffle()
        XCTAssertEqual(titles(engine), ["a", "x", "b", "c", "y"])
        XCTAssertEqual(engine.current?.track.title, "a")
    }

    // MARK: - Manual insertion

    func testPlayNextIsFIFOAndAddToQueueAppends() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 6))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 0)

        engine.playNext(makeTrack("x"))
        engine.playNext(makeTrack("y"))
        engine.addToQueue(makeTrack("z"))

        XCTAssertEqual(titles(engine), ["a", "x", "y", "b", "c", "z"])
        XCTAssertEqual(engine.entries.map(\.origin), [.context, .playNext, .playNext, .context, .context, .addToQueue])
        XCTAssertEqual(engine.currentIndex, 0)

        engine.playEntry(at: 3) // b
        engine.playNext(makeTrack("w"))
        XCTAssertEqual(titles(engine), ["a", "x", "y", "b", "w", "c", "z"])
        XCTAssertEqual(engine.currentIndex, 3)
        XCTAssertEqual(engine.current?.track.title, "b")

        // FIFO: a second play-next lands behind the existing play-next block.
        engine.playNext(makeTrack("v"))
        XCTAssertEqual(titles(engine), ["a", "x", "y", "b", "w", "v", "c", "z"])
    }

    func testInsertIntoEmptyQueueEstablishesCurrentWithoutPlaying() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 8))
        engine.playNext(makeTrack("x"))
        XCTAssertEqual(titles(engine), ["x"])
        XCTAssertEqual(engine.currentIndex, 0)
        XCTAssertEqual(engine.current?.origin, .playNext)
        XCTAssertNil(engine.nextIndex(manual: true))

        var other = QueueEngine(rng: SeededGenerator(seed: 8))
        other.addToQueue(makeTrack("y"))
        XCTAssertEqual(titles(other), ["y"])
        XCTAssertEqual(other.currentIndex, 0)
        XCTAssertEqual(other.current?.origin, .addToQueue)
        XCTAssertNil(other.nextIndex(manual: true))
    }

    // MARK: - Removal

    func testRemoveAdjustsCurrentIndex() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 9))
        engine.setContext(tracks: makeTracks(["a", "b", "c", "d"]), startingAt: 1)

        XCTAssertNil(engine.remove(at: 99))
        XCTAssertNil(engine.remove(at: -1))
        XCTAssertEqual(engine.currentIndex, 1)

        engine.remove(at: 3) // after current
        XCTAssertEqual(titles(engine), ["a", "b", "c"])
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertEqual(engine.current?.track.title, "b")

        engine.remove(at: 0) // before current shifts index down
        XCTAssertEqual(titles(engine), ["b", "c"])
        XCTAssertEqual(engine.currentIndex, 0)
        XCTAssertEqual(engine.current?.track.title, "b")

        engine.remove(at: 0) // removing current selects the next row
        XCTAssertEqual(titles(engine), ["c"])
        XCTAssertEqual(engine.currentIndex, 0)
        XCTAssertEqual(engine.current?.track.title, "c")

        engine.remove(at: 0)
        XCTAssertTrue(engine.entries.isEmpty)
        XCTAssertNil(engine.currentIndex)
        XCTAssertNil(engine.current)
    }

    func testRemoveCurrentAtEndSelectsClampedRow() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 10))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 2)
        engine.remove(at: 2)
        XCTAssertEqual(titles(engine), ["a", "b"])
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertEqual(engine.current?.track.title, "b")
    }

    func testRemoveCurrentMiddleSelectsNextRow() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 101))
        engine.setContext(tracks: makeTracks(["a", "b", "c", "d"]), startingAt: 1)
        engine.remove(at: 1)
        XCTAssertEqual(titles(engine), ["a", "c", "d"])
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertEqual(engine.current?.track.title, "c")
    }

    func testRemoveClearsStopAfterCurrentWhenQueueEmpties() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 102))
        engine.setContext(tracks: makeTracks(["a"]), startingAt: 0)
        engine.setStopAfterCurrent(true)
        engine.remove(at: 0)
        XCTAssertTrue(engine.entries.isEmpty)
        XCTAssertFalse(engine.stopAfterCurrent)
    }

    // MARK: - Move

    func testMoveKeepsSameEntryCurrent() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 12))
        engine.setContext(tracks: makeTracks(["a", "b", "c", "d"]), startingAt: 1)
        let currentID = engine.current?.entryID

        XCTAssertTrue(engine.move(from: 0, to: 2))
        XCTAssertEqual(titles(engine), ["b", "c", "a", "d"])
        XCTAssertEqual(engine.current?.entryID, currentID)
        XCTAssertEqual(engine.currentIndex, 0)

        XCTAssertTrue(engine.move(from: 3, to: 1))
        XCTAssertEqual(titles(engine), ["b", "d", "c", "a"])
        XCTAssertEqual(engine.current?.entryID, currentID)
        XCTAssertEqual(engine.currentIndex, 0)

        // Moving the current row keeps that same entry current at its new index.
        XCTAssertTrue(engine.move(from: 0, to: 2))
        XCTAssertEqual(titles(engine), ["d", "c", "b", "a"])
        XCTAssertEqual(engine.current?.entryID, currentID)
        XCTAssertEqual(engine.currentIndex, 2)

        XCTAssertFalse(engine.move(from: 0, to: 99))
        XCTAssertFalse(engine.move(from: 0, to: 0))
        XCTAssertEqual(titles(engine), ["d", "c", "b", "a"])
        XCTAssertEqual(engine.currentIndex, 2)
    }

    // MARK: - Persistence

    func testQueueStateJSONRoundTripAndEngineRestore() throws {
        var engine = QueueEngine(rng: SeededGenerator(seed: 14))
        engine.setContext(tracks: makeTracks(["a", "b", "c", "d"]), startingAt: 1)
        engine.setRepeatMode(.all)
        engine.toggleShuffle()
        engine.setStopAfterCurrent(true)
        engine.playEntry(at: 2)

        let state = engine.makeState()
        XCTAssertEqual(state.version, 1)
        XCTAssertTrue(state.shuffle)
        XCTAssertEqual(state.repeatMode, .all)
        XCTAssertTrue(state.stopAfterCurrent)
        XCTAssertEqual(state.currentIndex, 2)
        XCTAssertEqual(state.shuffleOriginalIDs?.count, 4)

        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(QueueState.self, from: data)
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(decoded.entries.map(\.entryID), state.entries.map(\.entryID))
        XCTAssertEqual(decoded.entries.map(\.track.id), state.entries.map(\.track.id))
        XCTAssertEqual(decoded.entries.map(\.origin), state.entries.map(\.origin))

        // Persistence contract keys: repeat (not repeatMode) and version 1.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertNotNil(object["entries"])
        XCTAssertNotNil(object["currentIndex"])
        XCTAssertNotNil(object["shuffle"])
        XCTAssertNotNil(object["shuffleOriginalIDs"])
        XCTAssertNotNil(object["repeat"])
        XCTAssertNil(object["repeatMode"])
        XCTAssertEqual(object["stopAfterCurrent"] as? Bool, true)

        var restored = QueueEngine(rng: SeededGenerator(seed: 15))
        try restored.restore(stateJSON: data)
        XCTAssertEqual(restored.entries, engine.entries)
        XCTAssertEqual(restored.currentIndex, engine.currentIndex)
        XCTAssertEqual(restored.repeatMode, .all)
        XCTAssertTrue(restored.stopAfterCurrent)
        XCTAssertTrue(restored.shuffle)
        XCTAssertEqual(restored.shuffleOriginalIDs, engine.shuffleOriginalIDs)
    }

    func testRestoreDropsMissingEntriesClampsIndexAndFixesShuffleIDs() {
        let tracks = makeTracks(["a", "b", "c", "d"])
        let entries = tracks.map { QueueEntry(track: $0, origin: .context) }
        let added = QueueEntry(track: makeTrack("e"), origin: .addToQueue)
        let state = QueueState(
            version: 1,
            entries: entries + [added],
            currentIndex: 2, // c
            shuffle: true,
            // b is dropped, b appears twice, and `added` is missing from the record.
            shuffleOriginalIDs: [entries[1].entryID, entries[0].entryID, entries[2].entryID, entries[3].entryID, entries[1].entryID],
            repeatMode: .all,
            stopAfterCurrent: false
        )

        var engine = QueueEngine(rng: SeededGenerator(seed: 18))
        engine.restore(state: state) { $0.track.title == "b" }

        XCTAssertEqual(titles(engine), ["a", "c", "d", "e"])
        XCTAssertEqual(engine.current?.track.title, "c")
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertEqual(
            engine.shuffleOriginalIDs ?? [],
            [entries[0].entryID, entries[2].entryID, entries[3].entryID, added.entryID]
        )
        XCTAssertEqual(engine.repeatMode, .all)
        XCTAssertTrue(engine.shuffle)
    }

    func testRestoreDroppingCurrentSelectsNextSurvivingEntry() {
        let entries = makeTracks(["a", "b", "c", "d"]).map { QueueEntry(track: $0, origin: .context) }
        let state = QueueState(
            version: 1,
            entries: entries,
            currentIndex: 1, // b, dropped
            shuffle: false,
            shuffleOriginalIDs: nil,
            repeatMode: .off,
            stopAfterCurrent: false
        )

        var engine = QueueEngine(rng: SeededGenerator(seed: 19))
        engine.restore(state: state) { $0.track.title == "b" }

        XCTAssertEqual(titles(engine), ["a", "c", "d"])
        XCTAssertEqual(engine.current?.track.title, "c")
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertNil(engine.shuffleOriginalIDs)
    }

    func testRestoreDroppingCurrentAtEndClampsToLastSurvivorAndNormalizesFlags() {
        let entries = makeTracks(["a", "b", "c"]).map { QueueEntry(track: $0, origin: .context) }
        let state = QueueState(
            version: 1,
            entries: entries,
            currentIndex: 2, // c, dropped
            shuffle: false,
            shuffleOriginalIDs: nil,
            repeatMode: .one,
            stopAfterCurrent: true
        )

        var engine = QueueEngine(rng: SeededGenerator(seed: 20))
        engine.restore(state: state) { $0.track.title == "c" }

        XCTAssertEqual(titles(engine), ["a", "b"])
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertEqual(engine.current?.track.title, "b")
        XCTAssertEqual(engine.repeatMode, .one)
        // repeat-one and stop-after-current cannot both stay armed.
        XCTAssertFalse(engine.stopAfterCurrent)
    }

    func testRestoreClampsOutOfRangeAndMissingCurrentIndex() {
        let entries = makeTracks(["a", "b", "c"]).map { QueueEntry(track: $0, origin: .context) }

        var high = QueueEngine(rng: SeededGenerator(seed: 21))
        high.restore(state: QueueState(version: 1, entries: entries, currentIndex: 99, repeatMode: .off))
        XCTAssertEqual(high.currentIndex, 2)
        XCTAssertEqual(high.current?.track.title, "c")

        var low = QueueEngine(rng: SeededGenerator(seed: 21))
        low.restore(state: QueueState(version: 1, entries: entries, currentIndex: -3, repeatMode: .off))
        XCTAssertEqual(low.currentIndex, 0)
        XCTAssertEqual(low.current?.track.title, "a")

        var missing = QueueEngine(rng: SeededGenerator(seed: 21))
        missing.restore(state: QueueState(version: 1, entries: entries, currentIndex: nil, repeatMode: .off))
        XCTAssertEqual(missing.currentIndex, 0)
    }

    func testRestoreDroppingAllEntriesClearsQueue() {
        let entries = makeTracks(["a", "b"]).map { QueueEntry(track: $0, origin: .context) }
        let state = QueueState(
            version: 1,
            entries: entries,
            currentIndex: 1,
            shuffle: true,
            shuffleOriginalIDs: entries.map(\.entryID),
            repeatMode: .all,
            stopAfterCurrent: true
        )

        var engine = QueueEngine(rng: SeededGenerator(seed: 22))
        engine.restore(state: state) { _ in true }

        XCTAssertTrue(engine.entries.isEmpty)
        XCTAssertNil(engine.currentIndex)
        XCTAssertNil(engine.current)
        XCTAssertEqual(engine.shuffleOriginalIDs ?? [], [UUID]())
        XCTAssertNil(engine.nextIndex(manual: true))
    }
}
