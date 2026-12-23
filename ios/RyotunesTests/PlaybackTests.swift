import AVFoundation
import Foundation
import MediaPlayer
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

    // MARK: - Gapless lookahead decisions

    func testLookaheadIndexDecisionsFollowCompletionSemantics() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 31))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 0)

        // Normal advance looks at the following row.
        XCTAssertEqual(PlaybackController.lookaheadIndex(in: engine), 1)

        // End of queue with repeat off: no lookahead.
        engine.playEntry(at: 2)
        XCTAssertNil(PlaybackController.lookaheadIndex(in: engine))

        // Repeat-all wraps to the first row.
        engine.setRepeatMode(.all)
        XCTAssertEqual(PlaybackController.lookaheadIndex(in: engine), 0)

        // Repeat-one loops the same item: nothing distinct to prepare.
        engine.setRepeatMode(.one)
        XCTAssertNil(PlaybackController.lookaheadIndex(in: engine))

        // Stop-after-current wins over natural advance even with repeat-all.
        engine.setRepeatMode(.all)
        engine.setStopAfterCurrent(true)
        XCTAssertNil(PlaybackController.lookaheadIndex(in: engine))

        // Disarming stop-after-current restores the wrap lookahead.
        engine.setStopAfterCurrent(false)
        XCTAssertEqual(PlaybackController.lookaheadIndex(in: engine), 0)
    }

    func testLookaheadIndexIsNilForSingleEntryRepeatAllLoop() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 32))
        engine.setContext(tracks: makeTracks(["only"]), startingAt: 0)
        engine.setRepeatMode(.all)
        // A single-row repeat-all would loop the same item: no distinct lookahead.
        XCTAssertNil(PlaybackController.lookaheadIndex(in: engine))
    }

    func testLookaheadIndexFollowsShuffleCompletionOrder() {
        let tracks = makeTracks(["a", "b", "c", "d", "e", "f"])
        var engine = QueueEngine(rng: SeededGenerator(seed: 7))
        engine.setContext(tracks: tracks, startingAt: 0)
        engine.toggleShuffle()

        let firstNext = PlaybackController.lookaheadIndex(in: engine)
        XCTAssertEqual(firstNext, 1)
        XCTAssertEqual(firstNext, engine.nextIndex(manual: false))
        // Seeded shuffle order is deterministic: a, c, e, b, d, f.
        XCTAssertEqual(firstNext.map { engine.entries[$0].track.title }, "c")

        engine.playEntry(at: 3) // b
        let secondNext = PlaybackController.lookaheadIndex(in: engine)
        XCTAssertEqual(secondNext, 4)
        XCTAssertEqual(secondNext, engine.nextIndex(manual: false))
        XCTAssertEqual(secondNext.map { engine.entries[$0].track.title }, "d")
    }

    // MARK: - Autoplay append

    func testAppendAutoplayDedupesCapsAndTagsOrigin() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 61))
        engine.setContext(tracks: makeTracks(["a", "b"]), startingAt: 0)

        let added = engine.appendAutoplay(makeTracks(["b", "c", "c", "d"]))
        XCTAssertEqual(added, 2)
        XCTAssertEqual(titles(engine), ["a", "b", "c", "d"])
        XCTAssertEqual(engine.entries.suffix(2).map(\.origin), [.autoplay, .autoplay])
        XCTAssertEqual(engine.currentIndex, 0)

        // A second call with only duplicates adds nothing.
        XCTAssertEqual(engine.appendAutoplay(makeTracks(["a", "c", "d"])), 0)
        XCTAssertEqual(engine.entries.count, 4)

        // At most 20 tracks are added per call.
        var many = QueueEngine(rng: SeededGenerator(seed: 62))
        many.setContext(tracks: makeTracks(["seed"]), startingAt: 0)
        let bulk = (0..<25).map { makeTrack("t\($0)") }
        XCTAssertEqual(many.appendAutoplay(bulk), 20)
        XCTAssertEqual(many.entries.count, 21)
        XCTAssertEqual(many.entries.last?.track.title, "t19")
        XCTAssertEqual(many.appendAutoplay(makeTracks(["t0"])), 0)

        // Appending to an empty queue establishes index 0.
        var empty = QueueEngine(rng: SeededGenerator(seed: 64))
        XCTAssertEqual(empty.appendAutoplay(makeTracks(["x"])), 1)
        XCTAssertEqual(empty.currentIndex, 0)
        XCTAssertEqual(empty.current?.origin, .autoplay)
    }

    func testAppendAutoplayKeepsShuffledEntriesInOriginalOrder() {
        var engine = QueueEngine(rng: SeededGenerator(seed: 63))
        engine.setContext(tracks: makeTracks(["a", "b", "c"]), startingAt: 0)
        engine.toggleShuffle()
        let before = engine.shuffleOriginalIDs ?? []
        XCTAssertEqual(before.count, 3)

        let added = engine.appendAutoplay(makeTracks(["x", "y"]))
        XCTAssertEqual(added, 2)
        let after = engine.shuffleOriginalIDs ?? []
        XCTAssertEqual(Array(after.prefix(before.count)), before)
        XCTAssertEqual(after.count, before.count + 2)
        let newEntryIDs = engine.entries.filter { $0.origin == .autoplay }.map(\.entryID)
        XCTAssertEqual(newEntryIDs.count, 2)
        XCTAssertEqual(Array(after.suffix(2)), newEntryIDs)

        // Turning shuffle off restores the original order with the autoplay
        // tracks at the end.
        engine.toggleShuffle()
        XCTAssertEqual(titles(engine), ["a", "b", "c", "x", "y"])
    }
}

/// `PlaybackController` restore / persist contract tests. They use a temporary
/// SQLite database and music root with a tiny WAV file; restore stays paused so
/// no audio session activation or real audio output is required.
final class PlaybackControllerTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDirectory(_ label: String = "playback") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ryotunes-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeSettings(in root: URL) throws -> (settings: SettingsStore, musicRoot: URL) {
        let db = try AppDatabase.open(path: root.appendingPathComponent("ryotunes.sqlite").path)
        let settings = SettingsStore(db: db)
        let musicRoot = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicRoot, withIntermediateDirectories: true)
        return (settings, musicRoot)
    }

    /// Writes a small 16-bit PCM sine-wave WAV using only AVAudioFile /
    /// AVAudioPCMBuffer, so it works in the simulator with no audio hardware.
    private func writeTestWAV(to url: URL, duration: Double = 0.25, sampleRate: Double = 44100) throws {
        let formatSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: formatSettings)
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(max(1, Int(sampleRate * duration)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(
                domain: "PlaybackTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Could not allocate audio buffer"]
            )
        }
        buffer.frameLength = frameCount
        if let channels = buffer.floatChannelData {
            let channelCount = Int(format.channelCount)
            for channel in 0..<channelCount {
                let samples = channels[channel]
                for frame in 0..<Int(frameCount) {
                    let phase = Float(frame) * 2 * Float.pi * 440 / Float(sampleRate)
                    samples[frame] = sinf(phase) * 0.1
                }
            }
        }
        try file.write(from: buffer)
    }

    /// Local track whose `localPath` is `<name>.wav` under the test music root.
    private func makeLocalTrack(_ name: String, duration: Double = 1.0) -> Track {
        let relativePath = "\(name).wav"
        return Track(
            id: Track.localID(relativePath: relativePath),
            title: name,
            artists: ["Artist"],
            album: "Album",
            duration: duration,
            source: .local,
            localPath: relativePath
        )
    }

    private func seedQueue(
        settings: SettingsStore,
        tracks: [Track],
        currentIndex: Int?,
        position: String?,
        repeatMode: RepeatMode = .off,
        stopAfterCurrent: Bool = false
    ) throws {
        let entries = tracks.map { QueueEntry(track: $0, origin: .context) }
        let state = QueueState(
            version: 1,
            entries: entries,
            currentIndex: currentIndex,
            shuffle: false,
            shuffleOriginalIDs: nil,
            repeatMode: repeatMode,
            stopAfterCurrent: stopAfterCurrent
        )
        let data = try JSONEncoder().encode(state)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        try settings.set(json, for: "queue_json")
        try settings.set(currentIndex.map { String($0) }, for: "queue_index")
        try settings.set(position, for: "queue_position")
    }

    private func persistedQueueState(_ settings: SettingsStore) throws -> QueueState {
        let json = try XCTUnwrap(settings.string("queue_json"), "queue_json was not persisted")
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try JSONDecoder().decode(QueueState.self, from: data)
    }

    /// Restore resolves the real asset duration asynchronously and clamps a
    /// pending seek once it arrives; wait until that settles (or time out).
    @MainActor
    private func waitForDurationAndClamp(_ controller: PlaybackController, timeout: TimeInterval = 10.0) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let duration = controller.duration
            let position = controller.position
            if duration > 0, position >= 0, position <= duration + 0.001 {
                return
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Polls a main-actor condition until it holds or the timeout elapses.
    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 10.0,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Remote (SoundCloud) track entry for restore tests; no network involved.
    private func makeRemoteTrack(
        id: String = "sc:track:123",
        title: String = "Remote",
        duration: Double = 180
    ) -> Track {
        Track(
            id: id,
            title: title,
            artists: ["Artist"],
            album: "",
            duration: duration,
            source: .soundcloud
        )
    }

    /// Thread-safe counter proving whether the injected resolver was called.
    private final class ResolveCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() {
            lock.lock()
            value += 1
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// Mirrors the `AppEnvironment` wiring: local tracks delegate to
    /// `localOnly`, remote tracks answer from `canPlayRemote` and resolve to a
    /// local temp file URL (so no test ever touches the network).
    private func makeStreamResolver(
        musicRoot: URL,
        streamURL: URL,
        canPlayRemote: Bool,
        counter: ResolveCounter? = nil
    ) -> TrackStreamResolver {
        let local = TrackStreamResolver.localOnly(musicRoot: musicRoot)
        return TrackStreamResolver(
            resolve: { track in
                if track.isLocal {
                    return try await local.resolve(track)
                }
                counter?.increment()
                return StreamInfo(url: streamURL, headers: [:], codec: "aac", expiresAt: nil)
            },
            canPlay: { track in
                if track.isLocal {
                    return local.canPlay(track)
                }
                return canPlayRemote
            }
        )
    }

    // MARK: - Restore

    @MainActor
    func testRestoreClampsSavedPositionAndRoundTripsQueueState() async throws {
        let root = try makeTempDirectory("restore-clamp")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 1, position: "9999")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.current?.id, tracks[1].id)
        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.queue.count, 2)
        XCTAssertGreaterThan(controller.duration, 0)
        XCTAssertGreaterThanOrEqual(controller.position, 0)
        XCTAssertLessThanOrEqual(controller.position, controller.duration + 0.01)
        XCTAssertNil(env.settings.string("queue_position"))

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.count, 2)
        XCTAssertEqual(state.entries.map(\.track.id), tracks.map(\.id))
        XCTAssertEqual(state.currentIndex, 1)
        XCTAssertEqual(env.settings.string("queue_index"), "1")
    }

    @MainActor
    func testRestoreAppliesNormalSavedPositionAndClearsKey() async throws {
        let root = try makeTempDirectory("restore-position")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let track = makeLocalTrack("a")
        try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        try seedQueue(settings: env.settings, tracks: [track], currentIndex: 0, position: "0.1")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.current?.id, track.id)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertGreaterThan(controller.duration, 0)
        XCTAssertGreaterThanOrEqual(controller.position, 0)
        XCTAssertLessThanOrEqual(controller.position, controller.duration + 0.01)
        XCTAssertLessThanOrEqual(controller.position, 0.11)
        XCTAssertNil(env.settings.string("queue_position"))
        XCTAssertEqual(env.settings.string("queue_index"), "0")
        XCTAssertEqual(try persistedQueueState(env.settings).entries.count, 1)
    }

    @MainActor
    func testRestoreDropsMissingLocalFileAndPersistsCleanedQueue() async throws {
        let root = try makeTempDirectory("restore-missing")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        // Delete the current track's file: it must be dropped on restore and the
        // surviving entry becomes current.
        try FileManager.default.removeItem(at: env.musicRoot.appendingPathComponent("b.wav"))
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 1, position: "0.05")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.queue.map(\.track.id), [tracks[0].id])
        XCTAssertEqual(controller.current?.id, tracks[0].id)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertGreaterThanOrEqual(controller.position, 0)
        XCTAssertLessThanOrEqual(controller.position, controller.duration + 0.01)
        XCTAssertNil(env.settings.string("queue_position"))

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.map(\.track.id), [tracks[0].id])
        XCTAssertEqual(state.currentIndex, 0)
        XCTAssertEqual(env.settings.string("queue_index"), "0")
    }

    @MainActor
    func testRestoreWithCorruptQueueJSONClearsState() async throws {
        let root = try makeTempDirectory("restore-corrupt")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        try env.settings.set("{not valid json", for: "queue_json")
        try env.settings.set("3", for: "queue_index")
        try env.settings.set("42", for: "queue_position")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()

        XCTAssertFalse(controller.isPlaying)
        XCTAssertTrue(controller.queue.isEmpty)
        XCTAssertNil(controller.current)
        XCTAssertNil(controller.currentIndex)
        XCTAssertNil(env.settings.string("queue_json"))
        XCTAssertNil(env.settings.string("queue_index"))
        XCTAssertNil(env.settings.string("queue_position"))
    }

    // MARK: - Remote restore (pass 2 resolver seam)

    @MainActor
    func testRestoreKeepsRemoteEntryWhenResolverCanPlayAndLoadsPaused() async throws {
        let root = try makeTempDirectory("restore-remote-keep")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let local = makeLocalTrack("a")
        try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(local.localPath)))
        let remote = makeRemoteTrack()
        // The resolver hands back a local temp WAV so the load succeeds offline.
        let streamURL = root.appendingPathComponent("remote-stream.wav")
        try writeTestWAV(to: streamURL, duration: 0.25)

        try seedQueue(settings: env.settings, tracks: [local, remote], currentIndex: 1, position: "9999")

        let counter = ResolveCounter()
        let resolver = makeStreamResolver(
            musicRoot: env.musicRoot,
            streamURL: streamURL,
            canPlayRemote: true,
            counter: counter
        )
        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot, resolver: resolver)
        controller.restore()

        // The remote entry resolves asynchronously and installs paused. The
        // restore position (9999 s) is clamped against the metadata duration
        // (180 s) immediately; the real asset duration may refine it later, but
        // AVFoundation's duration load can be slow/stalled on a headless
        // simulator, so the assertions do not depend on it.
        await waitUntil {
            counter.count >= 1 && controller.current?.id == remote.id && controller.duration > 0
        }

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.queue.count, 2)
        XCTAssertEqual(controller.current?.id, remote.id)
        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(counter.count, 1)
        XCTAssertNil(controller.lastError)
        XCTAssertGreaterThan(controller.duration, 0)
        XCTAssertGreaterThanOrEqual(controller.position, 0)
        XCTAssertLessThanOrEqual(controller.position, controller.duration + 0.01)
        XCTAssertNil(env.settings.string("queue_position"))

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.map(\.track.id), [local.id, remote.id])
        XCTAssertEqual(state.currentIndex, 1)
        XCTAssertEqual(env.settings.string("queue_index"), "1")
    }

    @MainActor
    func testRestoreDropsRemoteEntryWhenResolverCannotPlay() async throws {
        let root = try makeTempDirectory("restore-remote-drop")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let local = makeLocalTrack("a")
        try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(local.localPath)))
        let remote = makeRemoteTrack()
        let streamURL = root.appendingPathComponent("remote-stream.wav")
        try writeTestWAV(to: streamURL, duration: 0.25)

        try seedQueue(settings: env.settings, tracks: [local, remote], currentIndex: 1, position: "0")

        let counter = ResolveCounter()
        let resolver = makeStreamResolver(
            musicRoot: env.musicRoot,
            streamURL: streamURL,
            canPlayRemote: false,
            counter: counter
        )
        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot, resolver: resolver)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.queue.map(\.track.id), [local.id])
        XCTAssertEqual(controller.current?.id, local.id)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(counter.count, 0, "a dropped remote entry must not be resolved")
        XCTAssertNil(env.settings.string("queue_position"))

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.map(\.track.id), [local.id])
        XCTAssertEqual(state.currentIndex, 0)
        XCTAssertEqual(env.settings.string("queue_index"), "0")
    }

    @MainActor
    func testRestoreDropsRemoteEntryWithDefaultLocalOnlyResolver() async throws {
        let root = try makeTempDirectory("restore-remote-local-only")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let local = makeLocalTrack("a")
        try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(local.localPath)))
        let remote = makeRemoteTrack()
        try seedQueue(settings: env.settings, tracks: [local, remote], currentIndex: 1, position: "0")

        // No resolver injected: defaults to local files only, so the remote
        // current entry is dropped and the surviving local row becomes current.
        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.queue.map(\.track.id), [local.id])
        XCTAssertEqual(controller.current?.id, local.id)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertNil(env.settings.string("queue_position"))

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.map(\.track.id), [local.id])
        XCTAssertEqual(state.currentIndex, 0)
        XCTAssertEqual(env.settings.string("queue_index"), "0")
    }

    // MARK: - removeTracks

    @MainActor
    func testRemoveTracksRemovesMatchingEntriesAndPersistsQueue() async throws {
        let root = try makeTempDirectory("remove-tracks")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b"), makeLocalTrack("c")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 1, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        // Remove the entries around the current one; it stays current at index 0.
        controller.removeTracks(ids: [tracks[0].id, tracks[2].id])
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.queue.map(\.track.id), [tracks[1].id])
        XCTAssertEqual(controller.current?.id, tracks[1].id)
        XCTAssertEqual(controller.currentIndex, 0)

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.map(\.track.id), [tracks[1].id])
        XCTAssertEqual(state.currentIndex, 0)
        XCTAssertEqual(env.settings.string("queue_index"), "0")

        // Removing the last entry clears the queue and persisted keys.
        controller.removeTracks(ids: [tracks[1].id])
        XCTAssertFalse(controller.isPlaying)
        XCTAssertTrue(controller.queue.isEmpty)
        XCTAssertNil(controller.current)
        XCTAssertNil(controller.currentIndex)
        XCTAssertNil(env.settings.string("queue_json"))
        XCTAssertNil(env.settings.string("queue_index"))
        XCTAssertNil(env.settings.string("queue_position"))
    }

    @MainActor
    func testRemoveTracksBeforeCurrentKeepsCurrentAndUpdatesIndex() async throws {
        let root = try makeTempDirectory("remove-before-current")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b"), makeLocalTrack("c")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 2, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        controller.removeTracks(ids: [tracks[0].id])
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.queue.map(\.track.id), [tracks[1].id, tracks[2].id])
        XCTAssertEqual(controller.current?.id, tracks[2].id)
        XCTAssertEqual(controller.currentIndex, 1)

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.map(\.track.id), [tracks[1].id, tracks[2].id])
        XCTAssertEqual(state.currentIndex, 1)
        XCTAssertEqual(env.settings.string("queue_index"), "1")
    }

    // MARK: - Remote retry progress

    func testStreamRetryClearsOnlyAfterMeaningfulProgress() {
        // Long tracks need more than 5 s of playback, not just one 0.25 s tick.
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: 0.25, duration: 180))
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: 5.0, duration: 180))
        XCTAssertTrue(PlaybackController.hasMadeMeaningfulProgress(seconds: 5.25, duration: 180))
        // Short tracks clear once half the track has played.
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: 0.05, duration: 0.25))
        XCTAssertTrue(PlaybackController.hasMadeMeaningfulProgress(seconds: 0.125, duration: 0.25))
        // Long tracks rely on the 5 s rule (the half-duration rule only
        // matters for short tracks, capped at 30 s).
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: 5.0, duration: 60))
        XCTAssertTrue(PlaybackController.hasMadeMeaningfulProgress(seconds: 5.25, duration: 60))
        XCTAssertTrue(PlaybackController.hasMadeMeaningfulProgress(seconds: 29.9, duration: 60))
        // Unknown duration relies on the 5 s rule only.
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: 3, duration: 0))
        XCTAssertTrue(PlaybackController.hasMadeMeaningfulProgress(seconds: 6, duration: 0))
        // Zero, negative and non-finite values never count.
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: 0, duration: 180))
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: -1, duration: 180))
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: .nan, duration: 180))
        XCTAssertFalse(PlaybackController.hasMadeMeaningfulProgress(seconds: .infinity, duration: 180))
    }

    // MARK: - Volume persistence

    @MainActor
    func testVolumePersistsDebouncedAndFlushesAtResetPoint() async throws {
        let root = try makeTempDirectory("volume")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let track = makeLocalTrack("a")
        try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        try seedQueue(settings: env.settings, tracks: [track], currentIndex: 0, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        // Rapid drag ticks update the in-memory volume immediately but do not
        // write SQLite synchronously.
        for step in 1...5 {
            controller.volume = Double(step) / 10.0
        }
        XCTAssertEqual(controller.volume, 0.5, accuracy: 0.0001)
        XCTAssertNil(env.settings.string("volume"))

        // The trailing debounce writes the final value after ~250 ms idle.
        // Poll briefly: a headless simulator can stall the main actor in
        // AVFoundation for a while, delaying the debounce task.
        try await Task.sleep(nanoseconds: 600_000_000)
        await waitUntil(timeout: 10.0) { env.settings.string("volume") == "50" }
        XCTAssertEqual(env.settings.string("volume"), "50")

        // A flush point (clearing the queue resets the player) writes at once.
        controller.volume = 0.42
        controller.removeTracks(ids: [track.id])
        XCTAssertEqual(env.settings.string("volume"), "42")
    }

    // MARK: - Gapless lookahead and adoption

    @MainActor
    func testGaplessAdoptionAdvancesAndFiresOnTrackPlayedOncePerEntry() async throws {
        let root = try makeTempDirectory("gapless-adopt")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a", duration: 2.0), makeLocalTrack("b", duration: 2.0)]
        for track in tracks {
            try writeTestWAV(
                to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)),
                duration: 2.0
            )
        }
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 0, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[1].entryID)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)
        let firstGeneration = controller.generationForTesting
        let firstItem = try XCTUnwrap(controller.currentItemForTesting)

        var played: [String] = []
        controller.onTrackPlayed = { track in played.append(track.id) }

        // Entry 0 reaches its history threshold exactly once.
        controller.simulatePeriodicTickForTesting(seconds: 1.1, playing: true)
        XCTAssertEqual(played, [tracks[0].id])
        controller.simulatePeriodicTickForTesting(seconds: 1.2, playing: true)
        XCTAssertEqual(played, [tracks[0].id], "a play must be reported only once per entry")

        // Natural end adopts the queued lookahead without reloading.
        controller.simulateItemDidPlayToEndForTesting()

        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.current?.id, tracks[1].id)
        XCTAssertGreaterThan(controller.generationForTesting, firstGeneration)
        let adoptedItem = try XCTUnwrap(controller.currentItemForTesting)
        XCTAssertFalse(adoptedItem === firstItem)
        XCTAssertEqual(controller.position, 0, accuracy: 0.001)
        XCTAssertNil(controller.lookaheadIndexForTesting)
        XCTAssertNil(controller.lookaheadEntryIDForTesting)

        // Persisted queue index/position and Now Playing follow the adopted row.
        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.currentIndex, 1)
        XCTAssertEqual(env.settings.string("queue_index"), "1")
        XCTAssertEqual(Double(env.settings.string("queue_position") ?? "nan") ?? .nan, 0, accuracy: 0.001)
        XCTAssertEqual(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String,
            tracks[1].title
        )

        // Adoption resets playedReported so the new entry reports once too.
        controller.simulatePeriodicTickForTesting(seconds: 1.1, playing: true)
        XCTAssertEqual(played, [tracks[0].id, tracks[1].id])
        controller.simulatePeriodicTickForTesting(seconds: 1.2, playing: true)
        XCTAssertEqual(played, [tracks[0].id, tracks[1].id], "the adopted entry reports once")
    }

    @MainActor
    func testGaplessRepeatAllWrapsAndReprimesLookahead() async throws {
        let root = try makeTempDirectory("gapless-repeat-all")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(
            settings: env.settings,
            tracks: tracks,
            currentIndex: 1,
            position: "0",
            repeatMode: .all
        )

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.lookaheadIndexForTesting, 0)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[0].entryID)
        let generation = controller.generationForTesting

        controller.simulateItemDidPlayToEndForTesting()

        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(controller.current?.id, tracks[0].id)
        XCTAssertGreaterThan(controller.generationForTesting, generation)
        XCTAssertEqual(controller.position, 0, accuracy: 0.001)
        // The following entry is re-primed for the wrapped row.
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[1].entryID)
        XCTAssertNotNil(controller.lookaheadItemForTesting)
        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.currentIndex, 0)
        XCTAssertEqual(env.settings.string("queue_index"), "0")
    }

    @MainActor
    func testGaplessLookaheadInvalidatedOnRepeatStopQueueEditsAndKeptOnSeek() async throws {
        let root = try makeTempDirectory("gapless-invalidate")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [
            makeLocalTrack("a"),
            makeLocalTrack("b"),
            makeLocalTrack("c"),
            makeLocalTrack("d")
        ]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(
            settings: env.settings,
            tracks: Array(tracks.prefix(3)),
            currentIndex: 0,
            position: "0"
        )

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)

        // Repeat-one has no distinct lookahead; turning repeat off re-primes it.
        controller.setRepeatMode(.one)
        XCTAssertNil(controller.lookaheadIndexForTesting)
        XCTAssertNil(controller.lookaheadItemForTesting)
        XCTAssertEqual(controller.queuedItemCountForTesting, 1)

        controller.setRepeatMode(.off)
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)

        // Stop-after-current clears the lookahead; disarming re-primes it.
        controller.toggleStopAfterCurrent()
        XCTAssertNil(controller.lookaheadIndexForTesting)
        XCTAssertEqual(controller.queuedItemCountForTesting, 1)

        controller.toggleStopAfterCurrent()
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)

        // Inserting after the current row replaces the lookahead with the new next row.
        controller.playNext(tracks[3])
        XCTAssertEqual(controller.queue.map(\.track.id), [tracks[0].id, tracks[3].id, tracks[1].id, tracks[2].id])
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[1].entryID)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)

        // Removing and moving queue rows re-primes against the new next row.
        controller.removeFromQueue(at: 1)
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[1].entryID)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)

        controller.moveInQueue(from: 2, to: 1)
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[1].entryID)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)

        controller.toggleShuffle()
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[1].entryID)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)

        // Seeking must not disturb the queued lookahead.
        let lookaheadBeforeSeek = try XCTUnwrap(controller.lookaheadItemForTesting)
        let lookaheadEntryBeforeSeek = controller.lookaheadEntryIDForTesting
        controller.seek(to: 0.1)
        XCTAssertTrue(controller.lookaheadItemForTesting === lookaheadBeforeSeek)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, lookaheadEntryBeforeSeek)
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)
    }

    @MainActor
    func testManualNextReusesLocalLookaheadAndReprimesFollowingEntry() async throws {
        let root = try makeTempDirectory("gapless-manual-next")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b"), makeLocalTrack("c")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 0, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        let preloadedItem = try XCTUnwrap(controller.lookaheadItemForTesting)
        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        let generation = controller.generationForTesting

        controller.next()

        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.current?.id, tracks[1].id)
        XCTAssertGreaterThan(controller.generationForTesting, generation)
        XCTAssertTrue(
            controller.currentItemForTesting === preloadedItem,
            "manual next should reuse the preloaded local lookahead item"
        )
        XCTAssertEqual(controller.lookaheadIndexForTesting, 2)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[2].entryID)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)
    }

    @MainActor
    func testGaplessRemoteLookaheadResolvesOnceAndAdoptsWithoutReload() async throws {
        let root = try makeTempDirectory("gapless-remote")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let local = makeLocalTrack("a")
        try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(local.localPath)))
        let remote = makeRemoteTrack(id: "sc:track:777", title: "Remote Next", duration: 2.0)
        let streamURL = root.appendingPathComponent("remote-next.wav")
        try writeTestWAV(to: streamURL, duration: 2.0)
        try seedQueue(settings: env.settings, tracks: [local, remote], currentIndex: 0, position: "0")

        let counter = ResolveCounter()
        let resolver = makeStreamResolver(
            musicRoot: env.musicRoot,
            streamURL: streamURL,
            canPlayRemote: true,
            counter: counter
        )
        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot, resolver: resolver)
        controller.restore()

        await waitUntil(timeout: 10.0) {
            controller.lookaheadIndexForTesting == 1 && counter.count == 1
        }

        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(controller.lookaheadEntryIDForTesting, controller.queue[1].entryID)
        XCTAssertNotNil(controller.lookaheadItemForTesting)
        XCTAssertEqual(controller.queuedItemCountForTesting, 2)
        let generation = controller.generationForTesting

        controller.simulateItemDidPlayToEndForTesting()

        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.current?.id, remote.id)
        XCTAssertGreaterThan(controller.generationForTesting, generation)
        XCTAssertEqual(counter.count, 1, "adopting the resolved lookahead must not resolve it again")
        XCTAssertNil(controller.lastError)
        XCTAssertEqual(controller.position, 0, accuracy: 0.001)
        XCTAssertEqual(try persistedQueueState(env.settings).currentIndex, 1)
        XCTAssertEqual(env.settings.string("queue_index"), "1")
    }

    @MainActor
    func testLookaheadFailureIsSilentAndDoesNotDisturbCurrentEntry() async throws {
        let root = try makeTempDirectory("gapless-failure")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 0, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertEqual(controller.lookaheadIndexForTesting, 1)
        let generation = controller.generationForTesting
        let currentItem = try XCTUnwrap(controller.currentItemForTesting)

        controller.simulateLookaheadFailureForTesting(message: "lookahead failed")

        XCTAssertNil(controller.lookaheadIndexForTesting)
        XCTAssertNil(controller.lookaheadEntryIDForTesting)
        XCTAssertNil(controller.lookaheadItemForTesting)
        XCTAssertEqual(controller.queuedItemCountForTesting, 1)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(controller.current?.id, tracks[0].id)
        XCTAssertTrue(controller.currentItemForTesting === currentItem)
        XCTAssertEqual(controller.generationForTesting, generation)
        XCTAssertNil(controller.lastError, "a failing lookahead must not surface an error")

        // Manual next still advances to the following entry (paused) afterwards.
        controller.next()
        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(controller.current?.id, tracks[1].id)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertNil(controller.lastError)
    }

    @MainActor
    func testStopAfterCurrentEndHandlerPausesWithoutAdvancing() async throws {
        let root = try makeTempDirectory("gapless-stop-after")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(
            settings: env.settings,
            tracks: tracks,
            currentIndex: 0,
            position: "0",
            stopAfterCurrent: true
        )

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertTrue(controller.stopAfterCurrent)
        XCTAssertNil(controller.lookaheadIndexForTesting)

        controller.simulateItemDidPlayToEndForTesting()

        XCTAssertFalse(controller.stopAfterCurrent)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(controller.current?.id, tracks[0].id)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(try persistedQueueState(env.settings).currentIndex, 0)
    }

    @MainActor
    func testEndOfQueueWithRepeatOffPausesAtEnd() async throws {
        let root = try makeTempDirectory("gapless-end-queue")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let track = makeLocalTrack("a")
        try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        try seedQueue(settings: env.settings, tracks: [track], currentIndex: 0, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        XCTAssertNil(controller.lookaheadIndexForTesting)

        controller.simulateItemDidPlayToEndForTesting()

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertEqual(controller.current?.id, track.id)
        XCTAssertGreaterThanOrEqual(controller.position, 0)
    }

    // MARK: - Autoplay setting

    @MainActor
    func testAutoplayEnabledDefaultsTrueAndPersists() throws {
        let root = try makeTempDirectory("autoplay-setting")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        XCTAssertTrue(controller.autoplayEnabled, "autoplay defaults to on when the key is absent")
        XCTAssertNil(env.settings.string("autoplay"))

        controller.autoplayEnabled = false
        XCTAssertFalse(controller.autoplayEnabled)
        XCTAssertEqual(env.settings.string("autoplay"), "false")

        controller.autoplayEnabled = true
        XCTAssertTrue(controller.autoplayEnabled)
        XCTAssertEqual(env.settings.string("autoplay"), "true")

        try env.settings.set("false", for: "autoplay")
        let reloaded = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        XCTAssertFalse(reloaded.autoplayEnabled)
    }

    // MARK: - Loudness normalization

    @MainActor
    func testLoudnessNormalizationDefaultsTruePersistsAndAppliesEffectiveVolume() throws {
        let root = try makeTempDirectory("loudness-setting")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        XCTAssertTrue(controller.loudnessNormalizationEnabled, "loudness normalization defaults to on when the key is absent")
        XCTAssertNil(env.settings.string("loudness_normalization"))

        controller.volume = 0.8
        XCTAssertEqual(controller.volume, 0.8, accuracy: 0.0001)
        XCTAssertEqual(controller.playerVolumeForTesting, 0.8, accuracy: 0.0001)

        // Loudness 10 LUFS → gain -3 dB → 0.8 * 10^(-3/20) ≈ 0.5664.
        controller.applyLoudnessForTesting(10)
        XCTAssertEqual(controller.currentLoudnessDBForTesting ?? .nan, 10, accuracy: 0.0001)
        let attenuated = Float(0.8 * pow(10.0, -3.0 / 20.0))
        XCTAssertEqual(controller.playerVolumeForTesting, attenuated, accuracy: 0.0005)

        // Volume changes keep the base volume and re-apply the gain.
        controller.volume = 0.5
        XCTAssertEqual(controller.volume, 0.5, accuracy: 0.0001)
        XCTAssertEqual(controller.playerVolumeForTesting, attenuated * 0.5 / 0.8, accuracy: 0.0005)

        // Disabling normalization restores the base volume and persists "false".
        controller.loudnessNormalizationEnabled = false
        XCTAssertFalse(controller.loudnessNormalizationEnabled)
        XCTAssertEqual(env.settings.string("loudness_normalization"), "false")
        XCTAssertEqual(controller.playerVolumeForTesting, 0.5, accuracy: 0.0001)

        // Re-enabling applies the gain again and persists "true".
        controller.loudnessNormalizationEnabled = true
        XCTAssertTrue(controller.loudnessNormalizationEnabled)
        XCTAssertEqual(env.settings.string("loudness_normalization"), "true")
        XCTAssertEqual(controller.playerVolumeForTesting, attenuated * 0.5 / 0.8, accuracy: 0.0005)

        // A stream without loudness (or reset) plays at the base volume.
        controller.applyLoudnessForTesting(nil)
        XCTAssertNil(controller.currentLoudnessDBForTesting)
        XCTAssertEqual(controller.playerVolumeForTesting, 0.5, accuracy: 0.0001)

        // Clearing the queue resets loudness and the effective volume.
        controller.applyLoudnessForTesting(10)
        controller.clearQueue()
        XCTAssertNil(controller.currentLoudnessDBForTesting)
        XCTAssertEqual(controller.playerVolumeForTesting, 0.5, accuracy: 0.0001)

        // The persisted false setting survives a reload.
        try env.settings.set("false", for: "loudness_normalization")
        let reloaded = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        XCTAssertFalse(reloaded.loudnessNormalizationEnabled)
    }

    // MARK: - Clear queue

    @MainActor
    func testClearQueueStopsClearsPersistsEmptyAndIsSafeWhenEmpty() async throws {
        let root = try makeTempDirectory("clear-queue")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let tracks = [makeLocalTrack("a"), makeLocalTrack("b")]
        for track in tracks {
            try writeTestWAV(to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)))
        }
        try seedQueue(settings: env.settings, tracks: tracks, currentIndex: 1, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)
        let generationBefore = controller.generationForTesting
        XCTAssertEqual(controller.queue.count, 2)
        XCTAssertNotNil(controller.currentItemForTesting)

        controller.clearQueue()

        XCTAssertTrue(controller.queue.isEmpty)
        XCTAssertNil(controller.current)
        XCTAssertNil(controller.currentIndex)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.position, 0, accuracy: 0.001)
        XCTAssertEqual(controller.duration, 0, accuracy: 0.001)
        XCTAssertNil(controller.currentItemForTesting)
        XCTAssertNil(controller.lookaheadItemForTesting)
        XCTAssertNil(controller.lookaheadEntryIDForTesting)
        XCTAssertEqual(controller.queuedItemCountForTesting, 0)
        XCTAssertGreaterThan(controller.generationForTesting, generationBefore)
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)

        let state = try persistedQueueState(env.settings)
        XCTAssertTrue(state.entries.isEmpty)
        XCTAssertNil(state.currentIndex)
        XCTAssertNil(env.settings.string("queue_index"))
        XCTAssertNil(env.settings.string("queue_position"))

        // Safe when already empty.
        controller.clearQueue()
        XCTAssertTrue(controller.queue.isEmpty)
        XCTAssertNil(controller.currentIndex)
        XCTAssertTrue(try persistedQueueState(env.settings).entries.isEmpty)
    }

    // MARK: - Listen accrual

    @MainActor
    func testListenAccrualEmitsEveryFiveSecondsAndResetsOnPauseAndSeek() async throws {
        let root = try makeTempDirectory("listen-accrual")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let track = makeLocalTrack("a", duration: 1.0)
        try writeTestWAV(
            to: env.musicRoot.appendingPathComponent(try XCTUnwrap(track.localPath)),
            duration: 1.0
        )
        try seedQueue(settings: env.settings, tracks: [track], currentIndex: 0, position: "0")

        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot)
        controller.restore()
        await waitForDurationAndClamp(controller)

        var fakeNow = Date(timeIntervalSince1970: 10_000)
        controller.listenClockForTesting = { fakeNow }
        var emitted: [(String, Int)] = []
        controller.onListenAccrued = { id, ms in emitted.append((id, ms)) }

        // First playing tick establishes the baseline.
        controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        for _ in 0..<19 {
            fakeNow = fakeNow.addingTimeInterval(0.25)
            controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        }
        XCTAssertTrue(emitted.isEmpty, "4.75 s of accrual must not emit yet")
        fakeNow = fakeNow.addingTimeInterval(0.25)
        controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        XCTAssertEqual(emitted.count, 1)
        XCTAssertEqual(emitted.first?.0, track.id)
        XCTAssertEqual(emitted.first?.1, 5000)

        // Pause resets the accumulator and the tick baseline.
        for _ in 0..<8 {
            fakeNow = fakeNow.addingTimeInterval(0.25)
            controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        }
        fakeNow = fakeNow.addingTimeInterval(0.25)
        controller.simulatePeriodicTickForTesting(seconds: 0, playing: false)
        controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        for _ in 0..<19 {
            fakeNow = fakeNow.addingTimeInterval(0.25)
            controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        }
        XCTAssertEqual(emitted.count, 1, "the paused tick reset the accumulator")

        // Seek resets the accumulator too.
        for _ in 0..<8 {
            fakeNow = fakeNow.addingTimeInterval(0.25)
            controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        }
        controller.seek(to: 0.1)
        controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        for _ in 0..<19 {
            fakeNow = fakeNow.addingTimeInterval(0.25)
            controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        }
        XCTAssertEqual(emitted.count, 2, "seek reset the accumulator")
        fakeNow = fakeNow.addingTimeInterval(0.25)
        controller.simulatePeriodicTickForTesting(seconds: 0, playing: true)
        XCTAssertEqual(emitted.count, 3)
        XCTAssertEqual(emitted.last?.0, track.id)
        XCTAssertEqual(emitted.last?.1, 5000)
    }

    // MARK: - Autoplay extension

    func testShouldExtendAutoplayDecision() {
        let remote = [
            makeRemoteTrack(id: "sc:track:1", title: "One"),
            makeRemoteTrack(id: "sc:track:2", title: "Two"),
            makeRemoteTrack(id: "sc:track:3", title: "Three")
        ]
        let entries = remote.map { QueueEntry(track: $0, origin: .context) }
        let seed = entries.last?.track

        // Three remaining from index 0 is too far; two remaining is near tail.
        XCTAssertFalse(PlaybackController.shouldExtendAutoplay(
            entries: entries, currentIndex: 0, repeatMode: .off,
            autoplayEnabled: true, seed: seed
        ))
        XCTAssertTrue(PlaybackController.shouldExtendAutoplay(
            entries: entries, currentIndex: 1, repeatMode: .off,
            autoplayEnabled: true, seed: seed
        ))
        // Natural end at the tail always qualifies.
        XCTAssertTrue(PlaybackController.shouldExtendAutoplay(
            entries: entries, currentIndex: 0, repeatMode: .off,
            autoplayEnabled: true, seed: seed, atNaturalEnd: true
        ))
        // Disabled / repeating never extends.
        XCTAssertFalse(PlaybackController.shouldExtendAutoplay(
            entries: entries, currentIndex: 1, repeatMode: .off,
            autoplayEnabled: false, seed: seed
        ))
        XCTAssertFalse(PlaybackController.shouldExtendAutoplay(
            entries: entries, currentIndex: 1, repeatMode: .all,
            autoplayEnabled: true, seed: seed
        ))
        XCTAssertFalse(PlaybackController.shouldExtendAutoplay(
            entries: entries, currentIndex: 1, repeatMode: .one,
            autoplayEnabled: true, seed: seed
        ))
        XCTAssertFalse(PlaybackController.shouldExtendAutoplay(
            entries: [], currentIndex: nil, repeatMode: .off,
            autoplayEnabled: true, seed: seed
        ))
        // Local and radio seeds never extend.
        let localEntries = [QueueEntry(track: makeLocalTrack("a"), origin: .context)]
        XCTAssertFalse(PlaybackController.shouldExtendAutoplay(
            entries: localEntries, currentIndex: 0, repeatMode: .off,
            autoplayEnabled: true, seed: localEntries.last?.track
        ))
        let radio = Track(
            id: "RYOTUNES_RADIO:123",
            title: "Station",
            artists: ["Live Radio"],
            album: "Internet Radio",
            duration: 0,
            source: .radio
        )
        let radioEntries = [QueueEntry(track: radio, origin: .context)]
        XCTAssertFalse(PlaybackController.shouldExtendAutoplay(
            entries: radioEntries, currentIndex: 0, repeatMode: .off,
            autoplayEnabled: true, seed: radioEntries.last?.track
        ))
    }

    @MainActor
    func testAutoplayExtendsNearTailDedupesAndPersists() async throws {
        let root = try makeTempDirectory("autoplay-extend")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)

        let remoteTracks = [
            makeRemoteTrack(id: "sc:track:1", title: "One"),
            makeRemoteTrack(id: "sc:track:2", title: "Two")
        ]
        let streamURL = root.appendingPathComponent("remote-stream.wav")
        try writeTestWAV(to: streamURL, duration: 0.25)
        try seedQueue(settings: env.settings, tracks: remoteTracks, currentIndex: 0, position: "0")

        let resolver = makeStreamResolver(
            musicRoot: env.musicRoot,
            streamURL: streamURL,
            canPlayRemote: true
        )
        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot, resolver: resolver)
        let recorder = AutoplayRecorder()
        let related = [
            makeRemoteTrack(id: "sc:track:2", title: "Two"),
            makeRemoteTrack(id: "sc:track:3", title: "Three"),
            makeRemoteTrack(id: "sc:track:4", title: "Four")
        ]
        controller.autoplayNext = { seed, played in
            recorder.record(seed: seed, played: played)
            return related
        }

        controller.restore()
        await waitUntil(timeout: 10.0) { controller.queue.count == 4 }

        XCTAssertEqual(
            controller.queue.map(\.track.id),
            ["sc:track:1", "sc:track:2", "sc:track:3", "sc:track:4"]
        )
        XCTAssertEqual(
            controller.queue.map(\.origin),
            [.context, .context, .autoplay, .autoplay]
        )
        XCTAssertEqual(recorder.seedIDs, ["sc:track:2"])
        XCTAssertEqual(recorder.playedIDs.first, ["sc:track:1", "sc:track:2"])

        let state = try persistedQueueState(env.settings)
        XCTAssertEqual(state.entries.map(\.track.id), controller.queue.map(\.track.id))
    }

    @MainActor
    func testAutoplayDoesNotExtendWhenDisabledOrSeedIsLocal() async throws {
        // Disabled: remote near tail must not fetch.
        let root = try makeTempDirectory("autoplay-disabled")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)
        let remote = makeRemoteTrack(id: "sc:track:1", title: "One")
        let streamURL = root.appendingPathComponent("remote-stream.wav")
        try writeTestWAV(to: streamURL, duration: 0.25)
        try seedQueue(settings: env.settings, tracks: [remote], currentIndex: 0, position: "0")
        let resolver = makeStreamResolver(
            musicRoot: env.musicRoot,
            streamURL: streamURL,
            canPlayRemote: true
        )
        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot, resolver: resolver)
        controller.autoplayEnabled = false
        let disabledRecorder = AutoplayRecorder()
        let nine = makeRemoteTrack(id: "sc:track:9", title: "Nine")
        controller.autoplayNext = { seed, played in
            disabledRecorder.record(seed: seed, played: played)
            return [nine]
        }
        controller.restore()
        await waitUntil(timeout: 10.0) { controller.currentItemForTesting != nil }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(controller.queue.count, 1)
        XCTAssertTrue(disabledRecorder.seedIDs.isEmpty)

        // Local seed: enabled autoplay still must not extend local queues.
        let root2 = try makeTempDirectory("autoplay-local")
        defer { try? FileManager.default.removeItem(at: root2) }
        let env2 = try makeSettings(in: root2)
        let local = makeLocalTrack("a")
        try writeTestWAV(to: env2.musicRoot.appendingPathComponent(try XCTUnwrap(local.localPath)))
        try seedQueue(settings: env2.settings, tracks: [local], currentIndex: 0, position: "0")
        let localController = PlaybackController(settings: env2.settings, musicRoot: env2.musicRoot)
        let localRecorder = AutoplayRecorder()
        let localNine = makeRemoteTrack(id: "sc:track:9", title: "Nine")
        localController.autoplayNext = { seed, played in
            localRecorder.record(seed: seed, played: played)
            return [localNine]
        }
        localController.restore()
        await waitForDurationAndClamp(localController)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(localController.queue.count, 1)
        XCTAssertTrue(localRecorder.seedIDs.isEmpty)
    }

    @MainActor
    func testAutoplayTailStartsFirstNewEntryAndEmptyResultPauses() async throws {
        let root = try makeTempDirectory("autoplay-tail")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try makeSettings(in: root)
        let remote = makeRemoteTrack(id: "sc:track:1", title: "One")
        let streamURL = root.appendingPathComponent("remote-stream.wav")
        try writeTestWAV(to: streamURL, duration: 0.25)
        try seedQueue(settings: env.settings, tracks: [remote], currentIndex: 0, position: "0")
        try env.settings.set("false", for: "autoplay")

        let resolver = makeStreamResolver(
            musicRoot: env.musicRoot,
            streamURL: streamURL,
            canPlayRemote: true
        )
        let controller = PlaybackController(settings: env.settings, musicRoot: env.musicRoot, resolver: resolver)
        controller.restore()
        await waitUntil(timeout: 10.0) { controller.currentItemForTesting != nil }
        XCTAssertEqual(controller.queue.count, 1)

        let newTrack = makeRemoteTrack(id: "sc:track:5", title: "Five")
        controller.autoplayNext = { _, _ in [newTrack] }
        controller.autoplayEnabled = true
        controller.simulateItemDidPlayToEndForTesting(playing: true)

        await waitUntil(timeout: 10.0) {
            controller.queue.count == 2 && controller.currentIndex == 1
        }
        XCTAssertEqual(controller.current?.id, newTrack.id)
        XCTAssertEqual(controller.queue.map(\.origin), [.context, .autoplay])
        XCTAssertTrue(controller.isPlaying)
        XCTAssertEqual(try persistedQueueState(env.settings).currentIndex, 1)

        // Empty result at the tail pauses as before.
        let root2 = try makeTempDirectory("autoplay-tail-empty")
        defer { try? FileManager.default.removeItem(at: root2) }
        let env2 = try makeSettings(in: root2)
        let remote2 = makeRemoteTrack(id: "sc:track:1", title: "One")
        let streamURL2 = root2.appendingPathComponent("remote-stream.wav")
        try writeTestWAV(to: streamURL2, duration: 0.25)
        try seedQueue(settings: env2.settings, tracks: [remote2], currentIndex: 0, position: "0")
        try env2.settings.set("false", for: "autoplay")
        let resolver2 = makeStreamResolver(
            musicRoot: env2.musicRoot,
            streamURL: streamURL2,
            canPlayRemote: true
        )
        let controller2 = PlaybackController(settings: env2.settings, musicRoot: env2.musicRoot, resolver: resolver2)
        controller2.restore()
        await waitUntil(timeout: 10.0) { controller2.currentItemForTesting != nil }
        controller2.autoplayNext = { _, _ in [] }
        controller2.autoplayEnabled = true
        controller2.simulateItemDidPlayToEndForTesting(playing: true)
        await waitUntil(timeout: 10.0) { !controller2.isPlaying }
        XCTAssertEqual(controller2.queue.count, 1)
        XCTAssertEqual(controller2.currentIndex, 0)
        XCTAssertFalse(controller2.isPlaying)
    }
}

/// Thread-safe recorder for `autoplayNext` calls.
private final class AutoplayRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var seeds: [Track] = []
    private var played: [[String]] = []

    func record(seed: Track, played: [String]) {
        lock.lock()
        seeds.append(seed)
        self.played.append(played)
        lock.unlock()
    }

    var seedIDs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return seeds.map(\.id)
    }

    var playedIDs: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return played
    }
}

/// Duration clamp for streams whose container reports twice the real length
/// (YouTube progressive m4a on AVFoundation).
final class PlaybackDurationClampTests: XCTestCase {
    func testClampsOnlyClearlyDoubledAssetDurations() {
        // YouTube m4a: metadata 200 s, AVFoundation reports ~400 s.
        XCTAssertEqual(PlaybackController.clampedPlaybackDuration(assetDuration: 400, metadataDuration: 200), 200)
        XCTAssertEqual(PlaybackController.clampedPlaybackDuration(assetDuration: 396.5, metadataDuration: 200), 200)
        // Normal streams (SoundCloud, local files): asset and metadata agree.
        XCTAssertNil(PlaybackController.clampedPlaybackDuration(assetDuration: 200, metadataDuration: 200))
        XCTAssertNil(PlaybackController.clampedPlaybackDuration(assetDuration: 201.4, metadataDuration: 200))
        XCTAssertNil(PlaybackController.clampedPlaybackDuration(assetDuration: 290, metadataDuration: 200))
        // Unknown metadata or invalid asset durations are never clamped.
        XCTAssertNil(PlaybackController.clampedPlaybackDuration(assetDuration: 400, metadataDuration: 0))
        XCTAssertNil(PlaybackController.clampedPlaybackDuration(assetDuration: .nan, metadataDuration: 200))
        XCTAssertNil(PlaybackController.clampedPlaybackDuration(assetDuration: 400, metadataDuration: .infinity))
        XCTAssertNil(PlaybackController.clampedPlaybackDuration(assetDuration: 0, metadataDuration: 200))
    }
}

/// Queue -> playlist saver tests: YouTube Music path vs device playlist path.
final class QueuePlaylistSaverTests: XCTestCase {

    private final class StubPlaylistEditorProvider: MusicProvider, PlaylistEditor, @unchecked Sendable {
        let id: ProviderID = .youtube
        private let lock = NSLock()
        private var _createdTitles: [String] = []
        private var _added: [(playlistID: String, trackID: String)] = []
        var createdID = "PL123"
        var createError: Error?
        var addError: Error?

        var createdTitles: [String] {
            lock.lock()
            defer { lock.unlock() }
            return _createdTitles
        }

        var added: [(playlistID: String, trackID: String)] {
            lock.lock()
            defer { lock.unlock() }
            return _added
        }

        func createPlaylist(title: String) async throws -> String {
            if let createError { throw createError }
            lock.lock()
            _createdTitles.append(title)
            lock.unlock()
            return createdID
        }

        func addToPlaylist(playlistID: String, trackID: String) async throws {
            if let addError { throw addError }
            lock.lock()
            _added.append((playlistID, trackID))
            lock.unlock()
        }

        func removeFromPlaylist(playlistID: String, trackID: String, setVideoID: String) async throws {}

        func home() async throws -> [Shelf] { [] }
        func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage {
            SearchPage()
        }
        func searchMore(_ token: String) async throws -> SearchPage { SearchPage() }
        func track(id: String) async throws -> Track { throw ProviderError.notFound }
        func playlist(id: String) async throws -> PlaylistPage { throw ProviderError.notFound }
        func artist(id: String) async throws -> ArtistPage { throw ProviderError.notFound }
        func related(trackID: String) async throws -> [Track] { [] }
        func resolveStream(_ track: Track) async throws -> StreamInfo { throw ProviderError.unavailable }
        func library() async throws -> LibrarySnapshot { .empty }
        func rate(trackID: String, rating: Rating) async throws {}
    }

    private func makeTrack(id: String, title: String, source: ProviderID = .youtube) -> Track {
        Track(id: id, title: title, artists: ["Artist"], album: "Album", duration: 180, source: source)
    }

    private func makePlaylists() throws -> PlaylistStore {
        PlaylistStore(db: try AppDatabase.inMemory())
    }

    func testNormalizedTitleTrimsDefaultsAndTruncates() {
        XCTAssertEqual(QueuePlaylistSaver.normalizedTitle("  Road Trip  "), "Road Trip")
        XCTAssertEqual(QueuePlaylistSaver.normalizedTitle("   "), "Queue")
        XCTAssertEqual(QueuePlaylistSaver.normalizedTitle(""), "Queue")
        let long = String(repeating: "a", count: 200)
        XCTAssertEqual(QueuePlaylistSaver.normalizedTitle(long).count, 150)
    }

    @MainActor
    func testSaveToYouTubeMusicWhenSignedInEditorAndAllYouTube() async throws {
        let playlists = try makePlaylists()
        let provider = StubPlaylistEditorProvider()
        provider.createdID = "PL_RAW"
        let tracks = [
            makeTrack(id: "vid1", title: "One"),
            makeTrack(id: "vid2", title: "Two")
        ]

        let result = try await QueuePlaylistSaver.save(
            tracks: tracks,
            title: "  My Queue  ",
            provider: provider,
            signedIn: true,
            playlists: playlists
        )

        XCTAssertEqual(result.title, "My Queue")
        XCTAssertEqual(result.playlistID, "VLPL_RAW")
        XCTAssertEqual(result.destination, "YouTube Music")
        XCTAssertFalse(result.isDevicePlaylist)
        XCTAssertEqual(provider.createdTitles, ["My Queue"])
        XCTAssertEqual(provider.added.map { $0.playlistID }, ["PL_RAW", "PL_RAW"])
        XCTAssertEqual(provider.added.map { $0.trackID }, ["vid1", "vid2"])
        XCTAssertTrue(playlists.playlists().isEmpty, "YouTube saves must not create a device playlist")
    }

    @MainActor
    func testSaveFallsBackToDevicePlaylist() async throws {
        let playlists = try makePlaylists()
        let provider = StubPlaylistEditorProvider()
        let tracks = [
            makeTrack(id: "vid1", title: "One"),
            makeTrack(id: "LOCAL:a.mp3", title: "Local", source: .local)
        ]

        // Mixed sources: not all YouTube -> device playlist even when signed in.
        let mixed = try await QueuePlaylistSaver.save(
            tracks: tracks,
            title: "   ",
            provider: provider,
            signedIn: true,
            playlists: playlists
        )
        XCTAssertEqual(mixed.title, "Queue")
        XCTAssertEqual(mixed.destination, "On this iPhone")
        XCTAssertTrue(mixed.isDevicePlaylist)
        XCTAssertTrue(mixed.playlistID.hasPrefix(PlaylistStore.idPrefix))
        XCTAssertTrue(provider.createdTitles.isEmpty)
        XCTAssertEqual(playlists.tracks(in: mixed.playlistID).map(\.id), ["vid1", "LOCAL:a.mp3"])

        // Signed out: YouTube tracks still go to a device playlist.
        let youtubeTracks = [makeTrack(id: "vid3", title: "Three")]
        let signedOut = try await QueuePlaylistSaver.save(
            tracks: youtubeTracks,
            title: "Offline",
            provider: provider,
            signedIn: false,
            playlists: playlists
        )
        XCTAssertTrue(signedOut.isDevicePlaylist)
        XCTAssertEqual(signedOut.title, "Offline")
        XCTAssertEqual(signedOut.destination, "On this iPhone")
        XCTAssertTrue(provider.createdTitles.isEmpty)
        XCTAssertEqual(playlists.tracks(in: signedOut.playlistID).map(\.id), ["vid3"])

        // Provider without PlaylistEditor conformance: device path.
        let plain = try await QueuePlaylistSaver.save(
            tracks: youtubeTracks,
            title: "Plain",
            provider: nil,
            signedIn: true,
            playlists: playlists
        )
        XCTAssertTrue(plain.isDevicePlaylist)
    }

    @MainActor
    func testSaveEmptyQueueThrowsAndYouTubeErrorsPropagate() async throws {
        let playlists = try makePlaylists()
        let provider = StubPlaylistEditorProvider()
        do {
            _ = try await QueuePlaylistSaver.save(
                tracks: [],
                title: "Empty",
                provider: provider,
                signedIn: true,
                playlists: playlists
            )
            XCTFail("expected emptyQueue error")
        } catch let error as QueuePlaylistError {
            XCTAssertEqual(error, .emptyQueue)
            XCTAssertEqual(error.errorDescription, "There is nothing in the queue to save.")
        }

        provider.addError = ProviderError.offline
        do {
            _ = try await QueuePlaylistSaver.save(
                tracks: [makeTrack(id: "vid1", title: "One")],
                title: "Broken",
                provider: provider,
                signedIn: true,
                playlists: playlists
            )
            XCTFail("expected provider error to propagate")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .offline)
        }
        XCTAssertTrue(playlists.playlists().isEmpty)
    }
}
