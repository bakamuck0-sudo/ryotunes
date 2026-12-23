import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit

/// Owns queue state (via `QueueEngine`) and the AVQueuePlayer transport for
/// the playback lane. SwiftUI observes the read-only properties; mutations go
/// through the public methods below.
///
/// Local files load synchronously from `musicRoot`. Remote tracks (pass 2)
/// resolve their stream asynchronously through the injected
/// `TrackStreamResolver`; a generation token guards every async step so rapid
/// skips cancel earlier work. Entries the resolver cannot play are dropped on
/// restore.
///
/// Gapless playback uses `AVQueuePlayer` lookahead: after loading the current
/// entry the controller prepares the natural-completion next entry as the
/// second queue item (local items immediately, remote items after an async
/// resolve). Natural end-of-item completion adopts that queued item without
/// reloading; without a ready lookahead the existing end-of-item path runs.
@MainActor
@Observable
final class PlaybackController {

    // MARK: - Constants

    private enum Keys {
        static let volume = "volume"
        static let queueJSON = "queue_json"
        static let queueIndex = "queue_index"
        static let queuePosition = "queue_position"
        static let autoplay = "autoplay"
        static let loudnessNormalization = "loudness_normalization"
    }

    private static let previousRestartThreshold: Double = 5.0
    private static let positionPersistInterval: TimeInterval = 5.0
    private static let volumePersistDelayNanoseconds: UInt64 = 250_000_000
    private static let tickInterval = CMTime(seconds: 0.25, preferredTimescale: 600)
    /// Milliseconds of listened wall-time accrued before `onListenAccrued` fires.
    private static let listenEmitIntervalMs: Double = 5_000
    /// Upper bound for one tick's wall-time delta, guarding against suspended ticks.
    private static let listenMaxTickDelta: TimeInterval = 10.0

    // MARK: - Dependencies and observable state

    private let settings: SettingsStore
    private let musicRoot: URL
    private let resolver: TrackStreamResolver
    @ObservationIgnored private let equalizer: EqualizerController?
    private let artworkCache = NowPlayingArtworkCache()

    /// Source of truth for the queue. `@Observable` tracks mutations to this
    /// stored property; the public queue accessors below forward to it.
    private var engine = QueueEngine()

    private var volumeStorage: Double = 1.0
    private var autoplayStorage: Bool = true
    private var loudnessNormalizationStorage: Bool = true

    private(set) var isPlaying: Bool = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var lastError: String?

    /// Called on the main actor once per loaded queue entry when playback
    /// reaches `playedThreshold(duration:)` seconds. `AppEnvironment` wires
    /// this to `HistoryStore.record`.
    @ObservationIgnored var onTrackPlayed: ((Track) -> Void)?

    /// Autoplay continuation source: given the seed track (the last queue
    /// entry) and every track id currently in the queue, returns candidate
    /// tracks. `AppEnvironment` wires this to the seed provider's `related`.
    @ObservationIgnored var autoplayNext: (@Sendable (Track, [String]) async -> [Track])?

    /// Called on the main actor every 5 s of actually-heard wall time with the
    /// current track id and the accrued milliseconds. `AppEnvironment` wires
    /// this to `HistoryStore.addListenMs`.
    @ObservationIgnored var onListenAccrued: ((String, Int) -> Void)?

    // MARK: - Transport state (not observed by SwiftUI)

    @ObservationIgnored private var player = AVQueuePlayer()
    @ObservationIgnored private var currentItem: AVPlayerItem?
    /// Gapless lookahead item queued behind the current item (second item of
    /// the queue player). Metadata records the entry it was prepared for so
    /// adoption can verify the row still matches before advancing.
    @ObservationIgnored private var lookaheadItem: AVPlayerItem?
    @ObservationIgnored private var lookaheadIndex: Int?
    @ObservationIgnored private var lookaheadEntryID: UUID?
    @ObservationIgnored private var lookaheadGeneration: UInt64?
    @ObservationIgnored private var lookaheadDurationURL: URL?
    @ObservationIgnored private var lookaheadLoudnessDB: Double?
    @ObservationIgnored private var lookaheadResolveTask: Task<Void, Never>?
    @ObservationIgnored private var lookaheadSequence: UInt64 = 0
    @ObservationIgnored private var lookaheadFailedObserverToken: NSObjectProtocol?
    @ObservationIgnored private var lookaheadStatusObservation: NSKeyValueObservation?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var seekSequence: UInt64 = 0
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var resumeAfterPendingSeek = false
    @ObservationIgnored private var timeObserverToken: Any?
    @ObservationIgnored private var endObserverToken: NSObjectProtocol?
    @ObservationIgnored private var failedObserverToken: NSObjectProtocol?
    @ObservationIgnored private var itemStatusObservation: NSKeyValueObservation?
    @ObservationIgnored private var notificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var audioSessionConfigured = false
    @ObservationIgnored private var wasPlayingBeforeInterruption = false
    @ObservationIgnored private var lastPositionPersistDate = Date.distantPast
    @ObservationIgnored private var volumePersistTask: Task<Void, Never>?
    @ObservationIgnored private var lastPersistedVolumePercent: Int?
    /// True while a remote entry's stream resolve is in flight and no
    /// `AVPlayerItem` is installed yet. Lets `seek(to:)` queue a pending seek.
    @ObservationIgnored private var isResolvingRemote = false
    /// Per-entry stream re-resolve attempts after an item failure. Only the
    /// current entry is kept; cleared on success and when the entry changes.
    @ObservationIgnored private var streamRetryCounts: [UUID: Int] = [:]
    /// Position from which the current load's progress is measured when
    /// deciding whether playback is healthy enough to clear a retry count.
    /// Zero for a normal load; the resume position for a mid-track retry, so
    /// seeking back to the failure point never counts as healthy progress.
    @ObservationIgnored private var retryProgressBaseline: Double = 0
    /// Whether the current entry load has already reported its play through
    /// `onTrackPlayed`. Reset whenever an entry is loaded.
    @ObservationIgnored private var playedReported = false
    /// True when the item's asset duration was clearly longer than the
    /// provider's metadata duration (YouTube's progressive m4a states its
    /// length twice and AVFoundation adds the two), so `duration` is pinned to
    /// the metadata value and `forwardPlaybackEndTime` caps playback there.
    @ObservationIgnored private var durationClamped = false
    /// Provider-reported loudness (LUFS) of the currently loaded stream, or
    /// nil for local files and streams without `loudnessDb`.
    @ObservationIgnored private var currentLoudnessDB: Double?
    /// Autoplay fetch bookkeeping: only one fetch runs at a time and a stale
    /// result is discarded when the token or playback generation moved on.
    @ObservationIgnored private var autoplayFetchToken: UInt64 = 0
    @ObservationIgnored private var isFetchingAutoplay = false
    /// Wall-time listen accrual (pass 8): milliseconds accumulated since the
    /// last emission, the clock of the previous tick, and the track id the
    /// accrual belongs to. Reset on track change, pause, seek, clear/restore.
    @ObservationIgnored private var listenAccruedMs: Double = 0
    @ObservationIgnored private var lastListenTickDate: Date?
    @ObservationIgnored private var listenTrackID: String?
    /// Test seams: injectable clock and an override for the player-rate check
    /// so headless tests can drive accrual without real audio.
    @ObservationIgnored var listenClockForTesting: (() -> Date)?
    @ObservationIgnored private var listenPlayingOverrideForTesting: Bool?

    // MARK: - Public derived state

    var queue: [QueueEntry] { engine.entries }
    var currentIndex: Int? { engine.currentIndex }
    var current: Track? { engine.current?.track }

    var repeatMode: RepeatMode {
        get { engine.repeatMode }
        set { setRepeatMode(newValue) }
    }

    var shuffleEnabled: Bool {
        get { engine.shuffle }
        set {
            guard newValue != engine.shuffle else { return }
            toggleShuffle()
        }
    }

    var stopAfterCurrent: Bool {
        get { engine.stopAfterCurrent }
        set {
            guard newValue != engine.stopAfterCurrent else { return }
            toggleStopAfterCurrent()
        }
    }

    /// Whether the queue extends itself with related tracks near its tail.
    /// Persisted as `"true"` / `"false"` under the setting key `autoplay`;
    /// absent reads as `true`.
    var autoplayEnabled: Bool {
        get { autoplayStorage }
        set {
            autoplayStorage = newValue
            try? settings.set(newValue ? "true" : "false", for: Keys.autoplay)
        }
    }

    /// Whether YouTube streams are loudness-normalized. Persisted as
    /// `"true"` / `"false"` under the setting key `loudness_normalization`;
    /// absent reads as `true`. The base volume (`volume`) is unchanged; the
    /// AVPlayer volume is the effective (attenuated) value.
    var loudnessNormalizationEnabled: Bool {
        get { loudnessNormalizationStorage }
        set {
            loudnessNormalizationStorage = newValue
            try? settings.set(newValue ? "true" : "false", for: Keys.loudnessNormalization)
            applyEffectiveVolume()
        }
    }

    /// Playback volume, 0...1. Persisted as the integer percent setting "volume".
    /// The AVPlayer volume updates immediately; persistence is trailing-debounced
    /// (250 ms) and skipped when the rounded percent has not changed, so dragging
    /// never blocks the main actor on SQLite writes. Pause/stop/restore flush the
    /// final value immediately.
    var volume: Double {
        get { volumeStorage }
        set {
            let finite = newValue.isFinite ? newValue : 0
            let clamped = min(max(finite, 0), 1)
            guard clamped != volumeStorage else { return }
            volumeStorage = clamped
            applyEffectiveVolume()
            scheduleVolumePersist()
        }
    }

    // MARK: - Init

    /// Loads the persisted volume and installs remote commands, audio-session
    /// observers and the periodic time observer. Does not activate the audio
    /// session and does not restore a queue (call `restore()` for that).
    /// `musicRoot` resolves local track files (`localPath` relative paths).
    /// `resolver` defaults to local files only (`TrackStreamResolver.localOnly`);
    /// `AppEnvironment` injects one backed by the provider registry.
    /// `equalizer` is attached to every `AVPlayerItem` the controller creates
    /// (current, lookahead and media-services-reset rebuilds).
    init(
        settings: SettingsStore,
        musicRoot: URL = LocalPaths.musicRoot,
        resolver: TrackStreamResolver? = nil,
        equalizer: EqualizerController? = nil
    ) {
        self.settings = settings
        self.musicRoot = musicRoot
        self.resolver = resolver ?? TrackStreamResolver.localOnly(musicRoot: musicRoot)
        self.equalizer = equalizer
        let loadedVolume = Self.loadVolume(from: settings)
        self.volumeStorage = loadedVolume
        self.autoplayStorage = settings.bool(Keys.autoplay) ?? true
        self.loudnessNormalizationStorage = settings.bool(Keys.loudnessNormalization) ?? true
        self.lastPersistedVolumePercent = Int((loadedVolume * 100).rounded())
        applyEffectiveVolume()
        installTimeObserver()
        installNotificationObservers()
        installRemoteCommands()
    }

    /// Sets the AVPlayer volume from the base volume and the active stream's
    /// loudness attenuation. `volumeStorage` stays the user's base volume.
    private func applyEffectiveVolume() {
        let gain = loudnessNormalizationEnabled
            ? LoudnessNormalization.gainDB(for: currentLoudnessDB)
            : nil
        player.volume = Float(
            LoudnessNormalization.effectiveVolume(base: volumeStorage, gainDB: gain)
        )
    }

    private static func loadVolume(from settings: SettingsStore) -> Double {
        var percent = 100
        if let raw = settings.string(Keys.volume)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = Int(raw) {
            percent = parsed
        }
        let clamped = min(max(percent, 0), 100)
        return Double(clamped) / 100.0
    }

    // MARK: - Restore

    /// Restores the persisted queue from `queue_json` (with `queue_index` as
    /// the current index when present). Drops entries the resolver cannot play
    /// (`resolver.canPlay`: missing local files, or remote tracks whose
    /// provider is not registered), clamps the index, loads the current track
    /// paused and applies `queue_position` (clamped once the real duration is
    /// known), then clears `queue_position`. Remote current entries resolve
    /// asynchronously; the pending seek is applied when the resolved item's
    /// duration loads and playback stays paused.
    func restore() {
        guard engine.entries.isEmpty else { return }
        flushVolume()
        resetListenAccrual()
        cancelAutoplayFetch()

        guard let json = settings.string(Keys.queueJSON),
              let data = json.data(using: .utf8),
              var state = try? JSONDecoder().decode(QueueState.self, from: data) else {
            // Missing or corrupt queue state: drop the bad keys so the next
            // launch starts clean instead of decoding garbage again.
            clearPersistedQueueState()
            updateNowPlaying()
            return
        }

        if let rawIndex = settings.string(Keys.queueIndex)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = Int(rawIndex), !state.entries.isEmpty {
            state.currentIndex = min(max(parsed, 0), state.entries.count - 1)
        }

        let savedPosition = settings.string(Keys.queuePosition)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { Double($0) }

        let resolver = self.resolver
        var restored = QueueEngine()
        restored.restore(state: state, dropping: { entry in
            !resolver.canPlay(entry.track)
        })
        engine = restored

        guard !engine.entries.isEmpty, let index = engine.currentIndex else {
            engine = QueueEngine()
            resetPlayerState()
            clearPersistedQueueState()
            updateNowPlaying()
            return
        }

        engine.playEntry(at: index)
        let startPosition = savedPosition.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // loadCurrentEntry persists the cleaned queue (dropped missing files,
        // clamped index) through persistQueueState().
        loadCurrentEntry(autoplay: false, startPosition: startPosition)
        // queue_position is a one-shot restore value; consume it after applying.
        try? settings.set(nil, for: Keys.queuePosition)
        lastPositionPersistDate = Date.distantPast
    }

    // MARK: - Playback commands

    /// Replaces the queue with `tracks` and starts playing at `index` (clamped).
    func play(tracks: [Track], startingAt index: Int = 0) {
        guard !tracks.isEmpty else { return }
        let clamped = min(max(index, 0), tracks.count - 1)
        engine.setContext(tracks: tracks, startingAt: clamped)
        guard let currentIndex = engine.currentIndex else { return }
        engine.playEntry(at: currentIndex)
        lastError = nil
        loadCurrentEntry(autoplay: true)
    }

    func togglePlayPause() {
        if isPlaying {
            pausePlayback()
        } else {
            resumePlayback()
        }
    }

    /// Manual next: advances to the next entry, wrapping only with repeat-all.
    /// At the end with repeat-off (or repeat-one) this pauses if playing and is
    /// otherwise a no-op.
    func next() {
        guard !engine.entries.isEmpty else { return }
        if let nextIndex = engine.nextIndex(manual: true) {
            lastError = nil
            startTrack(at: nextIndex, autoplay: isPlaying, extendAutoplay: false)
        } else if isPlaying {
            pausePlayback()
        }
    }

    /// Restarts the current track when past 5 seconds; otherwise moves to the
    /// previous entry (wrapping only with repeat-all) or seeks to zero.
    func previous() {
        guard !engine.entries.isEmpty else { return }
        if position > Self.previousRestartThreshold {
            seek(to: 0)
            return
        }
        if let prevIndex = engine.previousIndex() {
            lastError = nil
            startTrack(at: prevIndex, autoplay: isPlaying, extendAutoplay: false)
        } else {
            seek(to: 0)
        }
    }

    /// Seeks to `seconds`, clamped to 0...duration, with zero tolerance.
    /// While a remote stream is still resolving there is no item yet: the
    /// clamped target is stored in `pendingSeek` and applied by `loadDuration`
    /// once the resolved item is installed, so the scrubber still responds.
    func seek(to seconds: Double) {
        if currentItem != nil {
            performSeek(to: seconds, updateInfo: true, persist: true)
            return
        }
        guard isResolvingRemote, engine.current != nil else { return }
        let finiteTarget = seconds.isFinite ? seconds : 0
        let upper = duration > 0 ? duration : max(0, finiteTarget)
        let clamped = min(max(finiteTarget, 0), upper)
        pendingSeek = clamped
        position = clamped
        isSeeking = true
        resetListenAccrual()
        persistPosition(force: !isPlaying)
        updateNowPlaying()
    }

    /// Plays the existing queue row at `index`.
    func playQueueEntry(at index: Int) {
        guard engine.entries.indices.contains(index) else { return }
        lastError = nil
        startTrack(at: index, autoplay: true)
    }

    /// Inserts `track` right after the current entry and any existing play-next
    /// block (FIFO). An empty queue gains the track as current, paused.
    func playNext(_ track: Track) {
        let wasEmpty = engine.entries.isEmpty
        engine.playNext(track)
        if wasEmpty, engine.currentIndex != nil {
            lastError = nil
            loadCurrentEntry(autoplay: false)
        } else {
            scheduleLookahead()
            persistQueueState()
        }
    }

    /// Appends `track` to the end of the queue. An empty queue gains the track
    /// as current, paused.
    func addToQueue(_ track: Track) {
        let wasEmpty = engine.entries.isEmpty
        engine.addToQueue(track)
        if wasEmpty, engine.currentIndex != nil {
            lastError = nil
            loadCurrentEntry(autoplay: false)
        } else {
            scheduleLookahead()
            persistQueueState()
        }
    }

    /// Removes a queue row. Removing the current row loads the new current row
    /// paused and persists; removing the last row clears playback state.
    func removeFromQueue(at index: Int) {
        guard engine.entries.indices.contains(index) else { return }
        let removedCurrent = engine.currentIndex == index
        engine.remove(at: index)
        if engine.entries.isEmpty {
            resetPlayerState()
            clearPersistedQueueState()
            updateNowPlaying()
            return
        }
        if removedCurrent {
            lastError = nil
            loadCurrentEntry(autoplay: false)
        } else {
            scheduleLookahead()
            persistQueueState()
        }
    }

    /// Removes every queue entry whose `track.id` is in `ids` (used after the
    /// library deletes local tracks). Rows are removed from the highest index
    /// down so earlier indices stay valid. When the current entry was removed,
    /// playback stops and the row that takes its place loads paused; when the
    /// queue empties, player and persisted queue state are cleared. Persists
    /// the updated queue and refreshes Now Playing.
    func removeTracks(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let snapshot = engine.entries
        guard snapshot.contains(where: { ids.contains($0.track.id) }) else { return }

        let removedCurrent: Bool
        if let index = engine.currentIndex, snapshot.indices.contains(index) {
            removedCurrent = ids.contains(snapshot[index].track.id)
        } else {
            removedCurrent = false
        }

        for index in snapshot.indices.reversed() where ids.contains(snapshot[index].track.id) {
            engine.remove(at: index)
        }

        if engine.entries.isEmpty {
            resetPlayerState()
            clearPersistedQueueState()
            updateNowPlaying()
            return
        }

        if removedCurrent {
            lastError = nil
            loadCurrentEntry(autoplay: false)
        } else {
            scheduleLookahead()
            persistQueueState()
        }
    }

    /// Moves a queue row. The same entry stays current, so the loaded item is
    /// not reloaded even when the current row is the one moved.
    func moveInQueue(from: Int, to: Int) {
        guard engine.move(from: from, to: to) else { return }
        scheduleLookahead()
        persistQueueState()
    }

    func toggleShuffle() {
        // A shuffle transition must not race an in-flight autoplay extension.
        cancelAutoplayFetch()
        engine.toggleShuffle()
        scheduleLookahead()
        persistQueueState()
    }

    func setRepeatMode(_ mode: RepeatMode) {
        engine.setRepeatMode(mode)
        scheduleLookahead()
        persistQueueState()
    }

    /// Empties the queue, stops playback and clears every transient player
    /// state (item, observers, lookahead, generation, retry/play counters),
    /// persists an empty `QueueState`, and clears Now Playing info. Safe to
    /// call when the queue is already empty.
    func clearQueue() {
        engine = QueueEngine()
        resetPlayerState()
        persistQueueState()
        try? settings.set(nil, for: Keys.queuePosition)
        updateNowPlaying()
    }

    func toggleStopAfterCurrent() {
        engine.toggleStopAfterCurrent()
        scheduleLookahead()
        persistQueueState()
    }

    // MARK: - Transport internals

    private func pausePlayback() {
        player.pause()
        isPlaying = false
        resetListenAccrual()
        flushVolume()
        persistPosition(force: true)
        updateNowPlaying()
    }

    private func resumePlayback() {
        guard engine.currentIndex.map({ engine.entries.indices.contains($0) }) ?? false else { return }
        if currentItem == nil {
            lastError = nil
            // Preserve a pending restore/media-reset seek when the item is not
            // installed yet (e.g. a remote resolve is still in flight or was
            // restarted); otherwise this loads from the start as before.
            loadCurrentEntry(autoplay: true, startPosition: pendingSeek)
            return
        }
        if duration > 0, position >= duration - 0.05 {
            reattachCurrentItemIfNeeded()
            performSeek(to: 0, updateInfo: false, persist: false)
        }
        activateAudioSession()
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    /// AVQueuePlayer can drop a finished item from its queue when there is no
    /// next item (repeat-one restart, or pressing play at the end of the queue).
    /// Reinstall the current item so seeking back to zero and playing works like
    /// the previous single-item AVPlayer.
    private func reattachCurrentItemIfNeeded() {
        guard let current = currentItem else { return }
        if player.currentItem !== current {
            player.replaceCurrentItem(with: current)
        }
    }

    private func startTrack(at index: Int, autoplay: Bool, extendAutoplay: Bool = true) {
        guard engine.entries.indices.contains(index) else { return }
        engine.playEntry(at: index)
        loadCurrentEntry(autoplay: autoplay, extendAutoplay: extendAutoplay)
    }

    /// Loads the engine's current entry into the AVQueuePlayer. Local files
    /// resolve synchronously (reusing a matching queued local lookahead item
    /// when the index and entry identity still match); remote tracks resolve
    /// asynchronously and install their item only if the generation and entry
    /// identity are still current. Any previous lookahead is invalidated and
    /// the loaded entry primes its own following lookahead.
    private func loadCurrentEntry(autoplay: Bool, startPosition: Double? = nil, extendAutoplay: Bool = true) {
        guard let index = engine.currentIndex, engine.entries.indices.contains(index) else { return }
        let entry = engine.entries[index]
        resetListenAccrual()
        cancelAutoplayFetch()
        currentLoudnessDB = nil
        applyEffectiveVolume()

        // Manual next/prev/jump onto a preloaded local entry: detach the queued
        // lookahead item and reuse it as the new current item. Remote lookahead
        // items are resolved fresh as current, matching pass-2 semantics.
        var reusableLocalItem: AVPlayerItem?
        if entry.track.isLocal {
            reusableLocalItem = detachLookaheadForReuse(index: index, entry: entry)
        }
        invalidateLookahead()

        generation &+= 1
        let gen = generation
        seekSequence &+= 1
        removeItemObservers()
        isResolvingRemote = false
        // Retry counters are per entry: leaving an entry forgets its attempts.
        streamRetryCounts = streamRetryCounts.filter { $0.key == entry.entryID }
        playedReported = false
        let metadataDuration = entry.track.duration > 0 ? entry.track.duration : 0
        // Clamp a restore/reset position against the known metadata duration
        // immediately so the UI never shows a bogus position while the real
        // asset duration is still loading; loadDuration refines the clamp once
        // the asset duration arrives.
        let clampedStart: Double? = startPosition.map { requested in
            let nonNegative = max(0, requested)
            return metadataDuration > 0 ? min(nonNegative, metadataDuration) : nonNegative
        }
        isSeeking = clampedStart != nil
        pendingSeek = clampedStart
        retryProgressBaseline = clampedStart ?? 0
        if clampedStart == nil {
            resumeAfterPendingSeek = false
        }
        position = clampedStart ?? 0
        duration = metadataDuration
        durationClamped = false
        lastError = nil

        if entry.track.isLocal {
            let item: AVPlayerItem
            let localURL = localMediaURL(for: entry.track)
            if let reusableLocalItem {
                item = reusableLocalItem
            } else if let localURL {
                item = AVPlayerItem(url: localURL)
                equalizer?.attach(to: item)
            } else {
                handleLoadFailure(message: "The audio file for this track is missing.")
                return
            }
            installLoadedItem(
                item,
                entry: entry,
                shouldPlay: autoplay,
                startPosition: clampedStart,
                generation: gen,
                durationURL: localURL,
                extendAutoplay: extendAutoplay
            )
        } else {
            beginRemoteResolve(
                entry: entry,
                generation: gen,
                autoplay: autoplay,
                startPosition: clampedStart,
                extendAutoplay: extendAutoplay
            )
        }
    }

    /// Installs a ready `AVPlayerItem` for the current entry and wires the
    /// observers, autoplay state, duration load, lookahead and persistence.
    /// Shared by the local fast path and the async remote-resolve paths.
    private func installLoadedItem(
        _ item: AVPlayerItem,
        entry: QueueEntry,
        shouldPlay: Bool,
        startPosition: Double?,
        generation gen: UInt64,
        durationURL: URL? = nil,
        loudnessDB: Double? = nil,
        extendAutoplay: Bool = true
    ) {
        currentItem = item
        isResolvingRemote = false
        currentLoudnessDB = loudnessDB
        applyEffectiveVolume()
        player.replaceCurrentItem(with: item)
        installItemObservers(for: item, generation: gen)

        if shouldPlay {
            activateAudioSession()
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }

        if startPosition == nil {
            position = 0
            persistPosition(force: true)
        }

        loadDuration(for: item, generation: gen, fallbackDuration: entry.track.duration, durationURL: durationURL)
        scheduleLookahead()
        persistQueueState()
        if extendAutoplay {
            maybeExtendAutoplay()
        }
    }

    /// Starts resolving a remote entry's stream off the main actor. Any
    /// previous item is detached immediately so ticks, seeks and failure
    /// notifications cannot touch it; `pendingSeek` / `resumeAfterPendingSeek`
    /// stay queued for `loadDuration` once the resolved item is installed.
    private func beginRemoteResolve(
        entry: QueueEntry,
        generation gen: UInt64,
        autoplay: Bool,
        startPosition: Double?,
        extendAutoplay: Bool = true
    ) {
        invalidateLookahead()
        currentItem = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        isResolvingRemote = true
        // Optimistic transport state, like the local `player.play()` path:
        // a pause during resolve flips this false and the item installs paused.
        isPlaying = autoplay

        let resolver = self.resolver
        let track = entry.track
        Task { @MainActor [weak self] in
            do {
                let stream = try await resolver.resolve(track)
                guard let self,
                      self.generation == gen,
                      self.engine.current?.entryID == entry.entryID else { return }
                self.installRemoteItem(
                    stream,
                    entry: entry,
                    shouldPlay: autoplay && self.isPlaying,
                    // `pendingSeek` may have been updated by a seek during the
                    // resolve; prefer it so the user's target is applied.
                    startPosition: self.pendingSeek ?? startPosition,
                    generation: gen,
                    extendAutoplay: extendAutoplay
                )
            } catch {
                guard let self,
                      self.generation == gen,
                      self.engine.current?.entryID == entry.entryID else { return }
                self.handleLoadFailure(message: Self.loadErrorMessage(for: error))
            }
        }
        // Persist the selected index and refresh Now Playing immediately (via
        // `persistQueueState`'s deferred update), matching `installLoadedItem`,
        // so lock-screen metadata is not stale while the resolve runs.
        persistQueueState()
    }

    /// Builds the `AVPlayerItem` for a resolved remote stream and installs it.
    /// The undocumented header-fields key is passed only when the stream
    /// actually carries extra HTTP headers.
    ///
    /// Deliberately does not clear `lastError`: a fresh load already clears it
    /// in `loadCurrentEntry`, while `fallBackAfterItemFailure` stores the
    /// failed entry's message *after* starting the async resolve for the next
    /// entry and expects it to survive this install. A successful retry clears
    /// its own error in `retryRemoteEntry`.
    private func installRemoteItem(
        _ stream: StreamInfo,
        entry: QueueEntry,
        shouldPlay: Bool,
        startPosition: Double?,
        generation gen: UInt64,
        extendAutoplay: Bool = true
    ) {
        let item = makePlayerItem(url: stream.url, headers: stream.headers)
        equalizer?.attach(to: item)
        installLoadedItem(
            item,
            entry: entry,
            shouldPlay: shouldPlay,
            startPosition: startPosition,
            generation: gen,
            durationURL: stream.url.isFileURL ? stream.url : nil,
            loudnessDB: stream.loudnessDB,
            extendAutoplay: extendAutoplay
        )
    }

    /// Builds an `AVPlayerItem` for `url`, passing the undocumented
    /// header-fields key only when the stream actually carries extra headers.
    private func makePlayerItem(url: URL, headers: [String: String]) -> AVPlayerItem {
        if headers.isEmpty {
            return AVPlayerItem(url: url)
        }
        let options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: url, options: options)
        return AVPlayerItem(asset: asset)
    }

    /// The current entry could not be loaded (missing local file or a failed
    /// stream resolve): stay on the row, paused, surface the error. The entry
    /// stays in the queue so a later play attempt retries it.
    private func handleLoadFailure(message: String) {
        DiagLog.shared.warn(source: "playback", target: engine.current?.track.id ?? "", message)
        resetListenAccrual()
        invalidateLookahead()
        currentItem = nil
        isResolvingRemote = false
        currentLoudnessDB = nil
        applyEffectiveVolume()
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        retryProgressBaseline = 0
        position = 0
        lastError = message
        persistQueueState()
    }

    private func loadDuration(
        for item: AVPlayerItem,
        generation gen: UInt64,
        fallbackDuration: Double,
        durationURL: URL? = nil
    ) {
        Task { @MainActor [weak self, weak item] in
            var loaded: Double?
            // Local files (and file-backed test streams) read their duration
            // from a standalone AVURLAsset: the item's own asset can stall for
            // seconds in a headless simulator while the player sets up audio,
            // whereas a plain URL asset answers immediately. Remote items fall
            // back to the item's asset.
            let durationAsset: AVAsset? = durationURL.map { AVURLAsset(url: $0) } ?? item?.asset
            if let durationAsset {
                do {
                    let time = try await durationAsset.load(.duration)
                    let seconds = time.seconds
                    if seconds.isFinite && seconds > 0 {
                        loaded = seconds
                    }
                } catch {
                    loaded = nil
                }
            }
            guard let self,
                  self.generation == gen,
                  let current = self.currentItem,
                  current === item else { return }

            if let loaded {
                if let clamped = Self.clampedPlaybackDuration(
                    assetDuration: loaded,
                    metadataDuration: fallbackDuration
                ) {
                    self.duration = clamped
                    self.durationClamped = true
                    current.forwardPlaybackEndTime = CMTime(
                        seconds: clamped,
                        preferredTimescale: 600
                    )
                } else {
                    self.duration = loaded
                    self.durationClamped = false
                }
            } else if fallbackDuration > 0 {
                self.duration = fallbackDuration
            }

            var updatedInfo = false
            if let pending = self.pendingSeek {
                self.pendingSeek = nil
                let upper = self.duration > 0 ? self.duration : max(0, pending)
                let clamped = min(max(pending, 0), upper)
                self.position = clamped
                self.performSeek(to: clamped, updateInfo: true, persist: false)
                updatedInfo = true
            } else if self.duration > 0, self.position > self.duration {
                // A user seek arrived while the real duration was loading and
                // was clamped against the fallback; clamp it again now.
                self.position = self.duration
            }

            // Media-services reset resume is independent of pendingSeek: a user
            // seek may have superseded the pending seek, but playback still
            // resumes once the duration is known.
            if self.resumeAfterPendingSeek {
                self.resumeAfterPendingSeek = false
                self.activateAudioSession()
                self.player.play()
                self.isPlaying = true
                self.updateNowPlaying()
            } else if !updatedInfo {
                self.updateNowPlaying()
            }
        }
    }

    private func performSeek(to seconds: Double, updateInfo: Bool, persist: Bool) {
        guard currentItem != nil else { return }
        let finiteTarget = seconds.isFinite ? seconds : 0
        let upper = duration > 0 ? duration : max(0, finiteTarget)
        let clamped = min(max(finiteTarget, 0), upper)
        // An explicit seek supersedes any seek queued by restore / media reset,
        // so a late loadDuration cannot override the user's target.
        pendingSeek = nil
        position = clamped
        isSeeking = true
        resetListenAccrual()
        seekSequence &+= 1
        let sequence = seekSequence
        let currentGeneration = generation
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.generation == currentGeneration, self.seekSequence == sequence else { return }
                self.isSeeking = false
            }
        }
        if persist {
            // A paused seek is a deliberate position: persist it immediately.
            // While playing the periodic tick throttles position writes.
            persistPosition(force: !isPlaying)
        }
        if updateInfo {
            updateNowPlaying()
        }
    }

    // MARK: - Gapless lookahead

    /// Index the gapless lookahead should prepare after the current entry, or
    /// `nil` when there is nothing distinct to prepare: end of queue with
    /// repeat off, repeat-one (loops the same item), stop-after-current (the
    /// one-shot stop wins over natural advance) or a single-entry repeat-all
    /// loop. Matches what `handleItemDidPlayToEnd` would advance to.
    nonisolated static func lookaheadIndex(in engine: QueueEngine) -> Int? {
        guard !engine.stopAfterCurrent,
              let index = engine.upcomingIndex(),
              index != engine.currentIndex else { return nil }
        return index
    }

    /// Invalidates any existing lookahead and prepares the entry that will
    /// follow the current entry on natural completion. Local next items are
    /// built and enqueued immediately; remote next items resolve asynchronously
    /// and are enqueued once resolved, guarded by generation and entry identity.
    private func scheduleLookahead() {
        invalidateLookahead()
        guard currentItem != nil,
              let currentIndex = engine.currentIndex,
              engine.entries.indices.contains(currentIndex),
              let nextIndex = Self.lookaheadIndex(in: engine),
              engine.entries.indices.contains(nextIndex),
              nextIndex != currentIndex else { return }
        let entry = engine.entries[nextIndex]
        let gen = generation
        if entry.track.isLocal {
            guard let url = localMediaURL(for: entry.track) else { return }
            let item = makePlayerItem(url: url, headers: [:])
            enqueueLookahead(
                item,
                index: nextIndex,
                entryID: entry.entryID,
                durationURL: url,
                loudnessDB: nil,
                generation: gen
            )
            return
        }

        lookaheadSequence &+= 1
        let sequence = lookaheadSequence
        let resolver = self.resolver
        let track = entry.track
        lookaheadResolveTask?.cancel()
        lookaheadResolveTask = Task { @MainActor [weak self] in
            do {
                let stream = try await resolver.resolve(track)
                guard let self,
                      !Task.isCancelled,
                      self.generation == gen,
                      self.lookaheadSequence == sequence,
                      self.currentItem != nil,
                      self.lookaheadItem == nil,
                      self.engine.currentIndex == currentIndex,
                      Self.lookaheadIndex(in: self.engine) == nextIndex,
                      self.engine.entries.indices.contains(nextIndex),
                      self.engine.entries[nextIndex].entryID == entry.entryID else { return }
                let item = self.makePlayerItem(url: stream.url, headers: stream.headers)
                self.enqueueLookahead(
                    item,
                    index: nextIndex,
                    entryID: entry.entryID,
                    durationURL: stream.url.isFileURL ? stream.url : nil,
                    loudnessDB: stream.loudnessDB,
                    generation: gen
                )
                self.lookaheadResolveTask = nil
            } catch {
                // A lookahead resolve failure is silent: the normal end-of-item
                // handler resolves the next entry when the current one ends.
                guard let self,
                      self.generation == gen,
                      self.lookaheadSequence == sequence else { return }
                self.lookaheadResolveTask = nil
            }
        }
    }

    /// Attaches the equalizer, inserts `item` after the current item in the
    /// queue player and records lookahead metadata. Never replaces the current
    /// item and never appends when the row/generation changed in the meantime.
    private func enqueueLookahead(
        _ item: AVPlayerItem,
        index: Int,
        entryID: UUID,
        durationURL: URL?,
        loudnessDB: Double? = nil,
        generation gen: UInt64
    ) {
        guard gen == generation,
              let current = currentItem,
              lookaheadItem == nil,
              engine.entries.indices.contains(index),
              engine.entries[index].entryID == entryID,
              Self.lookaheadIndex(in: engine) == index,
              player.items().contains(where: { $0 === current }),
              let lastItem = player.items().last else { return }
        equalizer?.attach(to: item)
        player.insert(item, after: lastItem)
        lookaheadItem = item
        lookaheadIndex = index
        lookaheadEntryID = entryID
        lookaheadGeneration = gen
        lookaheadDurationURL = durationURL
        lookaheadLoudnessDB = loudnessDB
        installLookaheadObservers(for: item, generation: gen)
    }

    /// Detaches a queued local lookahead item that is about to become current
    /// so `loadCurrentEntry` can reuse it without rebuilding the item.
    private func detachLookaheadForReuse(index: Int, entry: QueueEntry) -> AVPlayerItem? {
        guard let item = lookaheadItem,
              lookaheadIndex == index,
              lookaheadEntryID == entry.entryID else { return nil }
        if player.currentItem !== item, player.items().contains(where: { $0 === item }) {
            player.remove(item)
        }
        lookaheadSequence &+= 1
        lookaheadResolveTask?.cancel()
        lookaheadResolveTask = nil
        removeLookaheadObservers()
        lookaheadItem = nil
        lookaheadIndex = nil
        lookaheadEntryID = nil
        lookaheadGeneration = nil
        lookaheadDurationURL = nil
        lookaheadLoudnessDB = nil
        return item
    }

    /// Cancels any in-flight lookahead resolve and removes the queued lookahead
    /// item from the queue player without disturbing the current item. Safe to
    /// call repeatedly and when no lookahead exists.
    private func invalidateLookahead() {
        lookaheadSequence &+= 1
        lookaheadResolveTask?.cancel()
        lookaheadResolveTask = nil
        removeLookaheadObservers()
        if let item = lookaheadItem,
           player.currentItem !== item,
           player.items().contains(where: { $0 === item }) {
            player.remove(item)
        }
        lookaheadItem = nil
        lookaheadIndex = nil
        lookaheadEntryID = nil
        lookaheadGeneration = nil
        lookaheadDurationURL = nil
        lookaheadLoudnessDB = nil
    }

    // MARK: - Item observers

    private func installItemObservers(for item: AVPlayerItem, generation gen: UInt64) {
        removeItemObservers()
        let center = NotificationCenter.default
        let itemID = ObjectIdentifier(item)

        endObserverToken = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleItemDidPlayToEnd(itemID: itemID, generation: gen)
            }
        }

        failedObserverToken = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
            Task { @MainActor in
                self?.handleItemDidFail(itemID: itemID, generation: gen, message: message)
            }
        }

        // `AVPlayerItemFailedToPlayToEndTime` only fires for failures after
        // playback has started; load-time failures (403/404 on the HLS
        // playlist, unsupported codec, corrupt file) surface only as a failed
        // item status. KVO callbacks can arrive on any thread, so extract
        // Sendable identity values and hop to the main actor.
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let failedItemID = ObjectIdentifier(item)
            let message = item.error?.localizedDescription
            Task { @MainActor in
                self?.handleItemDidFail(itemID: failedItemID, generation: gen, message: message)
            }
        }
        // The item may already have failed before the observation was
        // installed (e.g. a rejected URL); report it asynchronously so the
        // install path finishes first.
        if item.status == .failed {
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleItemDidFail(itemID: itemID, generation: gen, message: message)
            }
        }
    }

    private func removeItemObservers() {
        let center = NotificationCenter.default
        if let token = endObserverToken {
            center.removeObserver(token)
            endObserverToken = nil
        }
        if let token = failedObserverToken {
            center.removeObserver(token)
            failedObserverToken = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
    }

    /// Installs failure observers on a queued lookahead item so a failing
    /// future stream can be dropped silently (or handled as current if the
    /// queue player already advanced to it). End-of-item handling is installed
    /// by `installItemObservers` once the item is adopted as current.
    private func installLookaheadObservers(for item: AVPlayerItem, generation gen: UInt64) {
        removeLookaheadObservers()
        let center = NotificationCenter.default
        let itemID = ObjectIdentifier(item)

        lookaheadFailedObserverToken = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
            Task { @MainActor in
                self?.handleLookaheadDidFail(itemID: itemID, generation: gen, message: message)
            }
        }

        lookaheadStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let failedItemID = ObjectIdentifier(item)
            let message = item.error?.localizedDescription
            Task { @MainActor in
                self?.handleLookaheadDidFail(itemID: failedItemID, generation: gen, message: message)
            }
        }
        if item.status == .failed {
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleLookaheadDidFail(itemID: itemID, generation: gen, message: message)
            }
        }
    }

    private func removeLookaheadObservers() {
        let center = NotificationCenter.default
        if let token = lookaheadFailedObserverToken {
            center.removeObserver(token)
            lookaheadFailedObserverToken = nil
        }
        lookaheadStatusObservation?.invalidate()
        lookaheadStatusObservation = nil
    }

    private func handleItemDidPlayToEnd(itemID: ObjectIdentifier, generation gen: UInt64) {
        guard gen == generation,
              let current = currentItem,
              ObjectIdentifier(current) == itemID else { return }
        guard engine.currentIndex.map({ engine.entries.indices.contains($0) }) ?? false else { return }
        resetListenAccrual()

        // Gapless adoption: when a lookahead item was queued for the natural
        // completion next entry, AVQueuePlayer has already advanced to it. Adopt
        // it without reloading so the transition has no gap.
        if let look = lookaheadItem,
           let lookIndex = lookaheadIndex,
           let lookEntryID = lookaheadEntryID,
           !engine.stopAfterCurrent,
           engine.repeatMode != .one,
           engine.entries.indices.contains(lookIndex),
           engine.entries[lookIndex].entryID == lookEntryID,
           Self.lookaheadIndex(in: engine) == lookIndex,
           player.items().contains(where: { $0 === look }) {
            adoptLookaheadItem(look, index: lookIndex, entryID: lookEntryID)
            return
        }
        // No adoptable lookahead: drop any stale queued item before the normal
        // end-of-item path (which replaces the current item / clears the queue).
        invalidateLookahead()

        // The stream played to completion: allow a future failure to retry.
        if let entryID = engine.current?.entryID {
            streamRetryCounts[entryID] = nil
        }
        retryProgressBaseline = 0

        let endPosition = duration > 0 ? duration : position
        position = endPosition

        if engine.stopAfterCurrent {
            // One-shot stop: clears the flag, pauses at the end of the row.
            _ = engine.advanceForCompletion()
            player.pause()
            isPlaying = false
            flushVolume()
            persistPosition(force: true)
            persistQueueState()
            return
        }

        if engine.repeatMode == .one {
            reattachCurrentItemIfNeeded()
            performSeek(to: 0, updateInfo: false, persist: false)
            activateAudioSession()
            player.play()
            isPlaying = true
            persistPosition(force: true)
            updateNowPlaying()
            return
        }

        if let nextIndex = engine.advanceForCompletion() {
            lastError = nil
            startTrack(at: nextIndex, autoplay: true)
        } else {
            // End of queue with repeat off: try an autoplay continuation at the
            // tail; pause as before when none is available.
            handleTailAutoplayOrPause()
        }
    }

    /// At the natural end of the queue tail: when autoplay may extend, fetch
    /// related tracks and start the first new entry playing; otherwise (or when
    /// the fetch yields nothing) pause at the end.
    private func handleTailAutoplayOrPause() {
        guard autoplayNext != nil,
              !isFetchingAutoplay,
              let seed = engine.entries.last?.track,
              Self.shouldExtendAutoplay(
                  entries: engine.entries,
                  currentIndex: engine.currentIndex,
                  repeatMode: engine.repeatMode,
                  autoplayEnabled: autoplayEnabled,
                  seed: seed,
                  atNaturalEnd: true
              ) else {
            pauseAtNaturalEnd()
            return
        }
        startAutoplayFetch(seed: seed, atTail: true)
    }

    /// Pauses at the end of the queue (repeat off, no continuation).
    private func pauseAtNaturalEnd() {
        player.pause()
        isPlaying = false
        flushVolume()
        persistPosition(force: true)
        updateNowPlaying()
    }

    /// Follows the lookahead item the queue player already advanced to on
    /// natural completion. Bumps the generation so callbacks from the ended
    /// item are ignored, advances the engine to the lookahead row, resets
    /// per-entry state, persists position/index and re-primes the following
    /// lookahead.
    private func adoptLookaheadItem(_ item: AVPlayerItem, index: Int, entryID: UUID) {
        guard engine.entries.indices.contains(index),
              engine.entries[index].entryID == entryID else {
            invalidateLookahead()
            return
        }
        let entry = engine.entries[index]
        let previousEntryID = engine.current?.entryID
        let durationURL = lookaheadDurationURL
        let adoptedLoudnessDB = lookaheadLoudnessDB

        generation &+= 1
        let gen = generation
        seekSequence &+= 1
        removeItemObservers()
        removeLookaheadObservers()
        lookaheadResolveTask?.cancel()
        lookaheadResolveTask = nil
        lookaheadSequence &+= 1
        lookaheadItem = nil
        lookaheadIndex = nil
        lookaheadEntryID = nil
        lookaheadGeneration = nil
        lookaheadDurationURL = nil
        lookaheadLoudnessDB = nil

        currentItem = item
        currentLoudnessDB = adoptedLoudnessDB
        applyEffectiveVolume()
        engine.playEntry(at: index)
        resetListenAccrual()
        isResolvingRemote = false
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        streamRetryCounts = streamRetryCounts.filter { $0.key == entry.entryID }
        if let previousEntryID {
            streamRetryCounts[previousEntryID] = nil
        }
        retryProgressBaseline = 0
        position = 0
        let itemDuration = item.duration.seconds
        if let clamped = Self.clampedPlaybackDuration(
            assetDuration: itemDuration,
            metadataDuration: entry.track.duration
        ) {
            duration = clamped
            durationClamped = true
            item.forwardPlaybackEndTime = CMTime(seconds: clamped, preferredTimescale: 600)
        } else if itemDuration.isFinite && itemDuration > 0 {
            duration = itemDuration
            durationClamped = false
        } else {
            duration = max(0, entry.track.duration)
            durationClamped = false
        }
        playedReported = false
        lastError = nil

        installItemObservers(for: item, generation: gen)
        if isPlaying {
            activateAudioSession()
            player.play()
        } else {
            player.pause()
        }
        persistPosition(force: true)
        loadDuration(
            for: item,
            generation: gen,
            fallbackDuration: entry.track.duration,
            durationURL: durationURL
        )
        persistQueueState()
        scheduleLookahead()
        maybeExtendAutoplay()
    }

    /// Handles a failure notification/KVO from a queued lookahead item. If the
    /// queue player already advanced to it, the item is adopted and the normal
    /// current-item failure path runs (retry once / fall back). Otherwise only
    /// that future item is removed and no error is surfaced for a track that
    /// has not started playing.
    private func handleLookaheadDidFail(itemID: ObjectIdentifier, generation gen: UInt64, message: String?) {
        guard let look = lookaheadItem, ObjectIdentifier(look) == itemID else { return }
        if player.currentItem === look, currentItem !== look {
            if let index = lookaheadIndex,
               let entryID = lookaheadEntryID,
               gen == lookaheadGeneration,
               engine.entries.indices.contains(index),
               engine.entries[index].entryID == entryID,
               Self.lookaheadIndex(in: engine) == index {
                adoptLookaheadItem(look, index: index, entryID: entryID)
                handleItemDidFail(itemID: itemID, generation: generation, message: message)
                return
            }
        }
        guard gen == lookaheadGeneration else { return }
        invalidateLookahead()
    }

    private func handleItemDidFail(itemID: ObjectIdentifier, generation gen: UInt64, message: String?) {
        guard gen == generation,
              let current = currentItem,
              ObjectIdentifier(current) == itemID else { return }
        let failureMessage = message ?? "Playback failed."
        DiagLog.shared.warn(source: "playback", target: engine.current?.track.id ?? "", failureMessage)

        // Remote streams carry signed, expiring URLs: re-resolve once and retry
        // the same entry before falling back to skipping/pausing. The per-entry
        // counter is cleared when the entry changes, when playback completes,
        // or only after meaningful playback progress past the retry point, so a
        // stream that resolves but fails immediately can never loop.
        if let entry = engine.current, !entry.track.isLocal {
            let attempts = streamRetryCounts[entry.entryID] ?? 0
            if attempts < 1 {
                streamRetryCounts[entry.entryID] = attempts + 1
                retryRemoteEntry(entry, wasPlaying: isPlaying, failureMessage: failureMessage)
                return
            }
        }

        fallBackAfterItemFailure(message: failureMessage)
    }

    /// Re-resolves the current remote entry after its item failed and installs
    /// a fresh item, resuming from the position reached before the failure.
    /// Bumps the generation so late callbacks from the failed item are
    /// ignored. If the re-resolve fails, falls back to the normal failure
    /// handling (skip paused or discard the item).
    private func retryRemoteEntry(_ entry: QueueEntry, wasPlaying: Bool, failureMessage: String) {
        let currentPosition = position.isFinite ? max(0, position) : 0
        let resume: Double
        if duration.isFinite, duration > 0 {
            resume = min(currentPosition, duration)
        } else {
            resume = currentPosition
        }
        generation &+= 1
        let gen = generation
        seekSequence &+= 1
        removeItemObservers()
        invalidateLookahead()
        currentItem = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentLoudnessDB = nil
        applyEffectiveVolume()
        isResolvingRemote = true
        // Queue the resume position as a pending seek: `installLoadedItem`
        // only consumes `pendingSeek` (via `loadDuration`), so it must be set
        // here for the fresh item to seek back instead of starting at 0.
        pendingSeek = resume > 0 ? resume : nil
        resumeAfterPendingSeek = false
        isSeeking = pendingSeek != nil
        position = resume
        retryProgressBaseline = resume
        isPlaying = wasPlaying
        lastError = failureMessage
        updateNowPlaying()

        let resolver = self.resolver
        let track = entry.track
        Task { @MainActor [weak self] in
            do {
                let stream = try await resolver.resolve(track)
                guard let self,
                      self.generation == gen,
                      self.engine.current?.entryID == entry.entryID else { return }
                // The retry succeeded: clear the error stored by the failed
                // attempt (`installRemoteItem` preserves `lastError` for
                // failure fallbacks that target a different entry).
                self.lastError = nil
                self.installRemoteItem(
                    stream,
                    entry: entry,
                    shouldPlay: wasPlaying && self.isPlaying,
                    // Honour a seek issued while the re-resolve was in flight.
                    startPosition: self.pendingSeek ?? (resume > 0 ? resume : nil),
                    generation: gen
                )
            } catch {
                guard let self,
                      self.generation == gen,
                      self.engine.current?.entryID == entry.entryID else { return }
                self.fallBackAfterItemFailure(message: failureMessage)
            }
        }
    }

    /// Pass-1 item-failure behaviour: pause, surface the error, honour
    /// stop-after-current, otherwise skip to the next row paused (never
    /// autoplay: with repeat-all every broken stream would loop), or discard
    /// the failed item when there is no next row.
    private func fallBackAfterItemFailure(message: String) {
        lastError = message
        player.pause()
        isPlaying = false
        flushVolume()
        persistPosition(force: true)

        if engine.stopAfterCurrent {
            // One-shot stop: consume the flag and stop on the failed row.
            _ = engine.advanceForCompletion()
            discardFailedItem()
            persistQueueState()
            return
        }

        if let nextIndex = engine.nextIndex(manual: true) {
            // Skip past the failed row and load the next one paused.
            startTrack(at: nextIndex, autoplay: false)
            lastError = message
            return
        }

        // No next row: clear the failed item so resume reloads it from scratch.
        discardFailedItem()
        updateNowPlaying()
    }

    /// Drops the failed AVPlayer item while keeping the queue row selected so
    /// the next play attempt reloads it. Bumps the generation so late duration
    /// loads or seek completions from the failed item are ignored.
    private func discardFailedItem() {
        generation &+= 1
        seekSequence &+= 1
        removeItemObservers()
        invalidateLookahead()
        resetListenAccrual()
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
        isResolvingRemote = false
        currentLoudnessDB = nil
        applyEffectiveVolume()
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        isPlaying = false
        playedReported = false
    }

    // MARK: - Autoplay continuation

    /// Pure decision for whether autoplay may extend the queue right now.
    /// Extension requires autoplay enabled, repeat off, a non-empty queue, a
    /// seed (last entry) that is not local or radio, and either a natural end
    /// at the queue tail or at most two entries remaining from `currentIndex`.
    nonisolated static func shouldExtendAutoplay(
        entries: [QueueEntry],
        currentIndex: Int?,
        repeatMode: RepeatMode,
        autoplayEnabled: Bool,
        seed: Track?,
        atNaturalEnd: Bool = false
    ) -> Bool {
        guard autoplayEnabled, repeatMode == .off, !entries.isEmpty else { return false }
        guard let seed = seed ?? entries.last?.track else { return false }
        guard seed.source != .local, seed.source != .radio else { return false }
        if atNaturalEnd { return true }
        let remaining = entries.count - (currentIndex ?? 0)
        return remaining <= 2
    }

    /// Starts an autoplay fetch when the queue is near its tail and no fetch is
    /// already running. Silent when the extension is not applicable.
    private func maybeExtendAutoplay() {
        guard autoplayNext != nil,
              !isFetchingAutoplay,
              let seed = engine.entries.last?.track,
              Self.shouldExtendAutoplay(
                  entries: engine.entries,
                  currentIndex: engine.currentIndex,
                  repeatMode: engine.repeatMode,
                  autoplayEnabled: autoplayEnabled,
                  seed: seed
              ) else { return }
        startAutoplayFetch(seed: seed, atTail: false)
    }

    /// Runs `autoplayNext` off the main actor and appends the returned tracks
    /// under a generation guard. At the tail, the first new entry starts
    /// playing; an empty result pauses as before. Fetch failures are silent.
    private func startAutoplayFetch(seed: Track, atTail: Bool) {
        guard let autoplayNext else {
            if atTail { pauseAtNaturalEnd() }
            return
        }
        let queueIDs = engine.entries.map { $0.track.id }
        let gen = generation
        isFetchingAutoplay = true
        autoplayFetchToken &+= 1
        let token = autoplayFetchToken
        Task { @MainActor [weak self] in
            let candidates = await autoplayNext(seed, queueIDs)
            guard let self, self.autoplayFetchToken == token else { return }
            self.isFetchingAutoplay = false
            guard self.generation == gen,
                  self.autoplayEnabled,
                  self.engine.repeatMode == .off,
                  !self.engine.entries.isEmpty else { return }
            let startIndex = self.engine.entries.count
            let added = self.engine.appendAutoplay(candidates)
            guard added > 0 else {
                if atTail { self.pauseAtNaturalEnd() }
                return
            }
            self.persistQueueState()
            if atTail {
                // A user pause during the wait cancels the auto-start; the
                // appended entries stay in the queue.
                guard self.isPlaying else { return }
                self.startTrack(at: startIndex, autoplay: true)
            } else {
                self.scheduleLookahead()
            }
        }
    }

    /// Invalidates any in-flight autoplay fetch so its result is discarded.
    private func cancelAutoplayFetch() {
        autoplayFetchToken &+= 1
        isFetchingAutoplay = false
    }

    // MARK: - Periodic time observer

    private func installTimeObserver() {
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: Self.tickInterval,
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor in
                self?.handlePeriodicTick(seconds)
            }
        }
    }

    private func handlePeriodicTick(_ seconds: Double) {
        guard currentItem != nil else { return }
        if !isSeeking, seconds.isFinite, seconds >= 0 {
            position = seconds
        }
        if !durationClamped, let itemDuration = currentItem?.duration {
            let value = itemDuration.seconds
            if value.isFinite && value > 0 {
                duration = value
            }
        }
        if isPlaying, let entryID = engine.current?.entryID,
           Self.hasMadeMeaningfulProgress(seconds: seconds - retryProgressBaseline, duration: duration) {
            // Playback progressed well past the failure point: the stream
            // works, so a later failure may retry the resolve once more. A
            // bare tick (or a seek back to the retry point) is not enough.
            streamRetryCounts[entryID] = nil
        }
        if isPlaying, !playedReported, let entry = engine.current,
           seconds.isFinite,
           seconds >= Self.playedThreshold(duration: duration > 0 ? duration : entry.track.duration) {
            // Report the play once per entry load: half the track or 30 s,
            // whichever is shorter (30 s while the duration is unknown).
            playedReported = true
            onTrackPlayed?(entry.track)
        }
        if isPlaying {
            persistPosition(force: false)
        }
        accrueListenTimeIfNeeded()
    }

    /// Accumulates listened wall-time between periodic ticks while audio is
    /// actually playing, emitting accrued milliseconds every 5 s for the
    /// current track id. Pauses and track changes reset the accumulator.
    private func accrueListenTimeIfNeeded() {
        let now = listenClockForTesting?() ?? Date()
        let activelyPlaying: Bool
        if let override = listenPlayingOverrideForTesting {
            activelyPlaying = override
        } else {
            activelyPlaying = isPlaying
                && (player.rate > 0 || player.timeControlStatus == .playing)
        }
        guard activelyPlaying, let trackID = engine.current?.track.id else {
            resetListenAccrual()
            return
        }
        guard listenTrackID == trackID else {
            resetListenAccrual()
            listenTrackID = trackID
            lastListenTickDate = now
            return
        }
        guard let last = lastListenTickDate else {
            lastListenTickDate = now
            return
        }
        lastListenTickDate = now
        let delta = now.timeIntervalSince(last)
        guard delta.isFinite, delta > 0 else { return }
        listenAccruedMs += min(delta, Self.listenMaxTickDelta) * 1000.0
        if listenAccruedMs >= Self.listenEmitIntervalMs {
            let ms = Int(listenAccruedMs.rounded())
            listenAccruedMs = 0
            onListenAccrued?(trackID, ms)
        }
    }

    private func resetListenAccrual() {
        listenAccruedMs = 0
        lastListenTickDate = nil
        listenTrackID = nil
    }

    /// YouTube's progressive m4a streams state their length twice (track
    /// header plus fragments); AVFoundation adds the two and reports roughly
    /// twice the real length, leaving the second half silent. When the asset
    /// duration is clearly longer than the provider metadata, return the
    /// metadata duration so callers can pin `duration` and cap playback with
    /// `forwardPlaybackEndTime`. Returns nil when the asset duration is sane.
    nonisolated static func clampedPlaybackDuration(
        assetDuration: Double,
        metadataDuration: Double
    ) -> Double? {
        guard metadataDuration.isFinite, metadataDuration > 0,
              assetDuration.isFinite, assetDuration > 0 else { return nil }
        guard assetDuration > metadataDuration * 1.5 else { return nil }
        return metadataDuration
    }

    /// Whether playback at `seconds` counts as meaningful progress for
    /// clearing a remote entry's retry budget: more than 5 s, or at least half
    /// the track when shorter (capped at 30 s) once the duration is known.
    nonisolated static func hasMadeMeaningfulProgress(seconds: Double, duration: Double) -> Bool {
        guard seconds.isFinite, seconds > 0 else { return false }
        if seconds > 5 { return true }
        guard duration.isFinite, duration > 0 else { return false }
        return seconds >= min(30, duration * 0.5)
    }

    /// Seconds of playback needed to count a play: half the track, capped at
    /// 30 s, or 30 s when the duration is unknown (Go `playedThreshold`).
    nonisolated static func playedThreshold(duration: Double) -> Double {
        duration > 0 ? min(duration / 2, 30) : 30
    }

    // MARK: - Audio session

    private func configureAudioSessionIfNeeded() {
        guard !audioSessionConfigured else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            audioSessionConfigured = true
        } catch {
            lastError = "Could not configure audio playback: \(error.localizedDescription)"
        }
    }

    private func activateAudioSession() {
        configureAudioSessionIfNeeded()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            lastError = "Could not start audio playback: \(error.localizedDescription)"
        }
    }

    private func installNotificationObservers() {
        let center = NotificationCenter.default

        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeRaw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
            let optionsRaw = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            Task { @MainActor in
                self?.handleInterruption(type: type, shouldResume: shouldResume)
            }
        })

        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonRaw = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
            Task { @MainActor in
                self?.handleRouteChange(reason: reason)
            }
        })

        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleMediaServicesReset()
            }
        })
    }

    private func handleInterruption(type: AVAudioSession.InterruptionType?, shouldResume: Bool) {
        guard let type else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                player.pause()
                isPlaying = false
                resetListenAccrual()
                flushVolume()
                persistPosition(force: true)
                updateNowPlaying()
            }
        case .ended:
            let resume = shouldResume && wasPlayingBeforeInterruption
            wasPlayingBeforeInterruption = false
            guard resume, engine.currentIndex != nil else { return }
            if currentItem == nil {
                lastError = nil
                loadCurrentEntry(autoplay: true, startPosition: pendingSeek)
                return
            }
            if duration > 0, position >= duration - 0.05 {
                reattachCurrentItemIfNeeded()
                performSeek(to: 0, updateInfo: false, persist: false)
            }
            activateAudioSession()
            player.play()
            isPlaying = true
            updateNowPlaying()
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reason: AVAudioSession.RouteChangeReason?) {
        guard let reason, reason == .oldDeviceUnavailable else { return }
        if isPlaying {
            pausePlayback()
        }
    }

    /// Media services were reset: rebuild the AVPlayer and reload the current
    /// entry at its last known position, resuming only if it was playing.
    private func handleMediaServicesReset() {
        let wasPlaying = isPlaying
        let resumePosition = position
        let hadTrack = engine.current != nil

        // The reset invalidates the audio session's configuration: reconfigure
        // the category before the next play.
        audioSessionConfigured = false
        flushVolume()
        resetListenAccrual()
        cancelAutoplayFetch()

        invalidateLookahead()
        generation &+= 1
        seekSequence &+= 1
        removeItemObservers()
        currentItem = nil
        isResolvingRemote = false
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        isPlaying = false
        retryProgressBaseline = 0
        playedReported = false
        lastPositionPersistDate = Date.distantPast
        rebuildPlayer()

        guard hadTrack else {
            updateNowPlaying()
            return
        }
        if resumePosition > 0 {
            resumeAfterPendingSeek = wasPlaying
            loadCurrentEntry(autoplay: false, startPosition: resumePosition)
        } else {
            loadCurrentEntry(autoplay: wasPlaying, startPosition: nil)
        }
    }

    private func rebuildPlayer() {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        let fresh = AVQueuePlayer()
        player = fresh
        applyEffectiveVolume()
        installTimeObserver()
        // Defensive: if a current item is still attached, restore it on the new
        // queue player and re-prime lookahead. Media-services reset normally
        // clears `currentItem` first and reloads through `loadCurrentEntry`,
        // which also attaches the equalizer and reinstalls item observers.
        if let item = currentItem {
            equalizer?.attach(to: item)
            player.replaceCurrentItem(with: item)
            scheduleLookahead()
        }
    }

    // MARK: - Remote commands and Now Playing

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = false
        center.pauseCommand.isEnabled = false
        center.stopCommand.isEnabled = false
        center.changePlaybackRateCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.ratingCommand.isEnabled = false
        center.likeCommand.isEnabled = false
        center.dislikeCommand.isEnabled = false
        center.bookmarkCommand.isEnabled = false

        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        _ = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        _ = center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        _ = center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        _ = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let positionEvent = event as? MPChangePlaybackPositionCommandEvent {
                let target = positionEvent.positionTime
                Task { @MainActor in self?.seek(to: target) }
            }
            return .success
        }
    }

    /// Writes Now Playing info and playback state. Called only on track change,
    /// play, pause, seek, stop and restore — never from the periodic tick.
    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = engine.current?.track else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let trackID = track.id
        let artwork = artworkCache.artwork(for: track, onLoaded: { @MainActor [weak self] in
            // Artwork finished decoding off-main: refresh Now Playing only if
            // this track is still current.
            guard let self, self.current?.id == trackID else { return }
            self.updateNowPlaying()
        })
        let info = NowPlayingInfoBuilder.info(
            track: track,
            elapsed: position,
            duration: duration,
            isPlaying: isPlaying,
            queueIndex: engine.currentIndex,
            queueCount: engine.entries.count,
            artwork: artwork
        )
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    // MARK: - Persistence

    private func persistQueueState() {
        // Keep lock-screen/Control Center metadata in sync with queue edits
        // (reorder, shuffle, insert, remove, track deletion). Not called from
        // the periodic tick, so this adds no per-tick cost.
        defer { updateNowPlaying() }
        let state = engine.makeState()
        guard let data = try? JSONEncoder().encode(state),
              let json = String(data: data, encoding: .utf8) else {
            lastError = "Could not encode the queue."
            return
        }
        try? settings.set(json, for: Keys.queueJSON)
        if let index = engine.currentIndex {
            try? settings.set(String(index), for: Keys.queueIndex)
        } else {
            try? settings.set(nil, for: Keys.queueIndex)
        }
    }

    private func scheduleVolumePersist() {
        volumePersistTask?.cancel()
        volumePersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.volumePersistDelayNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.volumePersistTask = nil
            self.persistVolumeIfNeeded()
        }
    }

    /// Writes the rounded volume percent only when it differs from the last
    /// persisted value.
    private func persistVolumeIfNeeded() {
        let percent = Int((volumeStorage * 100).rounded())
        guard percent != lastPersistedVolumePercent else { return }
        lastPersistedVolumePercent = percent
        try? settings.set(String(percent), for: Keys.volume)
    }

    /// Cancels a pending debounced volume write and persists the final value.
    private func flushVolume() {
        volumePersistTask?.cancel()
        volumePersistTask = nil
        persistVolumeIfNeeded()
    }

    private func persistPosition(force: Bool) {
        guard engine.currentIndex != nil else { return }
        let now = Date()
        if !force, now.timeIntervalSince(lastPositionPersistDate) < Self.positionPersistInterval {
            return
        }
        lastPositionPersistDate = now
        let clamped = position.isFinite ? max(0, position) : 0
        try? settings.set(String(clamped), for: Keys.queuePosition)
    }

    private func clearPersistedQueueState() {
        try? settings.set(nil, for: Keys.queueJSON)
        try? settings.set(nil, for: Keys.queueIndex)
        try? settings.set(nil, for: Keys.queuePosition)
    }

    // MARK: - Reset helpers

    private func resetPlayerState() {
        flushVolume()
        cancelAutoplayFetch()
        resetListenAccrual()
        generation &+= 1
        seekSequence &+= 1
        removeItemObservers()
        invalidateLookahead()
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
        isResolvingRemote = false
        currentLoudnessDB = nil
        applyEffectiveVolume()
        streamRetryCounts.removeAll()
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        isPlaying = false
        position = 0
        duration = 0
        durationClamped = false
        retryProgressBaseline = 0
        playedReported = false
        lastPositionPersistDate = Date.distantPast
    }

    // MARK: - Test hooks (internal)

    var lookaheadIndexForTesting: Int? { lookaheadIndex }
    var lookaheadEntryIDForTesting: UUID? { lookaheadEntryID }
    var lookaheadItemForTesting: AVPlayerItem? { lookaheadItem }
    var currentItemForTesting: AVPlayerItem? { currentItem }
    var queuedItemCountForTesting: Int { player.items().count }
    var generationForTesting: UInt64 { generation }
    var currentLoudnessDBForTesting: Double? { currentLoudnessDB }
    var playerVolumeForTesting: Float { player.volume }

    /// Test seam: sets the active stream's loudness and re-applies the
    /// effective volume without resolving a real stream.
    func applyLoudnessForTesting(_ loudnessDB: Double?) {
        currentLoudnessDB = loudnessDB
        applyEffectiveVolume()
    }

    /// Drives the natural end-of-item handler for the current item without
    /// waiting on real audio playback. `playing` optionally overrides the
    /// playing flag (used by tail-autoplay tests without real audio).
    func simulateItemDidPlayToEndForTesting(playing: Bool? = nil) {
        guard let current = currentItem else { return }
        if let playing { isPlaying = playing }
        handleItemDidPlayToEnd(itemID: ObjectIdentifier(current), generation: generation)
    }

    /// Drives the lookahead failure path for the queued lookahead item.
    func simulateLookaheadFailureForTesting(message: String? = nil) {
        guard let item = lookaheadItem else { return }
        handleLookaheadDidFail(
            itemID: ObjectIdentifier(item),
            generation: lookaheadGeneration ?? generation,
            message: message
        )
    }

    /// Drives the periodic tick with an explicit playing flag so history
    /// threshold tests do not depend on real audio playback.
    func simulatePeriodicTickForTesting(seconds: Double, playing: Bool) {
        let previous = isPlaying
        isPlaying = playing
        let previousOverride = listenPlayingOverrideForTesting
        listenPlayingOverrideForTesting = playing
        handlePeriodicTick(seconds)
        listenPlayingOverrideForTesting = previousOverride
        isPlaying = previous
    }

    // MARK: - Local file resolution and error copy

    /// Existing file URL for a local track under `musicRoot`, or `nil` when the
    /// track is not local or its file is missing.
    private func localMediaURL(for track: Track) -> URL? {
        TrackStreamResolver.localFileURL(for: track, musicRoot: musicRoot)
    }

    /// Short user-facing copy for a failed remote stream resolve. Provider
    /// errors carry their own UI copy; anything else falls back to the system
    /// description.
    private static func loadErrorMessage(for error: Error) -> String {
        if let providerError = error as? ProviderError {
            return providerError.userMessage
        }
        return error.localizedDescription
    }
}
