import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit

/// Owns queue state (via `QueueEngine`) and the AVPlayer transport for the
/// playback lane. SwiftUI observes the read-only properties; mutations go
/// through the public methods below.
///
/// Pass 1 plays local files only. Non-local entries are dropped on restore and
/// fail gracefully if played directly.
@MainActor
@Observable
final class PlaybackController {

    // MARK: - Constants

    private enum Keys {
        static let volume = "volume"
        static let queueJSON = "queue_json"
        static let queueIndex = "queue_index"
        static let queuePosition = "queue_position"
    }

    private static let previousRestartThreshold: Double = 5.0
    private static let positionPersistInterval: TimeInterval = 5.0
    private static let volumePersistDelayNanoseconds: UInt64 = 250_000_000
    private static let tickInterval = CMTime(seconds: 0.25, preferredTimescale: 600)

    // MARK: - Dependencies and observable state

    private let settings: SettingsStore
    private let musicRoot: URL
    private let artworkCache = NowPlayingArtworkCache()

    /// Source of truth for the queue. `@Observable` tracks mutations to this
    /// stored property; the public queue accessors below forward to it.
    private var engine = QueueEngine()

    private var volumeStorage: Double = 1.0

    private(set) var isPlaying: Bool = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var lastError: String?

    // MARK: - Transport state (not observed by SwiftUI)

    @ObservationIgnored private var player = AVPlayer()
    @ObservationIgnored private var currentItem: AVPlayerItem?
    @ObservationIgnored private var preloadedItem: AVPlayerItem?
    @ObservationIgnored private var preloadedIndex: Int?
    @ObservationIgnored private var preloadedEntryID: UUID?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var seekSequence: UInt64 = 0
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var resumeAfterPendingSeek = false
    @ObservationIgnored private var timeObserverToken: Any?
    @ObservationIgnored private var endObserverToken: NSObjectProtocol?
    @ObservationIgnored private var failedObserverToken: NSObjectProtocol?
    @ObservationIgnored private var notificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var audioSessionConfigured = false
    @ObservationIgnored private var wasPlayingBeforeInterruption = false
    @ObservationIgnored private var lastPositionPersistDate = Date.distantPast
    @ObservationIgnored private var volumePersistTask: Task<Void, Never>?
    @ObservationIgnored private var lastPersistedVolumePercent: Int?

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
            player.volume = Float(clamped)
            scheduleVolumePersist()
        }
    }

    // MARK: - Init

    /// Loads the persisted volume and installs remote commands, audio-session
    /// observers and the periodic time observer. Does not activate the audio
    /// session and does not restore a queue (call `restore()` for that).
    /// `musicRoot` resolves local track files (`localPath` relative paths).
    init(settings: SettingsStore, musicRoot: URL = LocalPaths.musicRoot) {
        self.settings = settings
        self.musicRoot = musicRoot
        let loadedVolume = Self.loadVolume(from: settings)
        self.volumeStorage = loadedVolume
        self.lastPersistedVolumePercent = Int((loadedVolume * 100).rounded())
        self.player.volume = Float(loadedVolume)
        self.player.actionAtItemEnd = .none
        installTimeObserver()
        installNotificationObservers()
        installRemoteCommands()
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
    /// the current index when present). Drops entries that cannot play in pass 1
    /// (non-local providers, missing local files), clamps the index, loads the
    /// current track paused and applies `queue_position` (clamped once the real
    /// duration is known), then clears `queue_position`.
    func restore() {
        guard engine.entries.isEmpty else { return }
        flushVolume()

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

        var restored = QueueEngine()
        restored.restore(state: state, dropping: { entry in
            !self.isPlayableInPassOne(entry.track)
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
            startTrack(at: nextIndex, autoplay: isPlaying)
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
            startTrack(at: prevIndex, autoplay: isPlaying)
        } else {
            seek(to: 0)
        }
    }

    /// Seeks to `seconds`, clamped to 0...duration, with zero tolerance.
    func seek(to seconds: Double) {
        guard currentItem != nil else { return }
        performSeek(to: seconds, updateInfo: true, persist: true)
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
            schedulePreload()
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
            schedulePreload()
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
            schedulePreload()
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
            schedulePreload()
            persistQueueState()
        }
    }

    /// Moves a queue row. The same entry stays current, so the loaded item is
    /// not reloaded even when the current row is the one moved.
    func moveInQueue(from: Int, to: Int) {
        guard engine.move(from: from, to: to) else { return }
        schedulePreload()
        persistQueueState()
    }

    func toggleShuffle() {
        engine.toggleShuffle()
        schedulePreload()
        persistQueueState()
    }

    func setRepeatMode(_ mode: RepeatMode) {
        engine.setRepeatMode(mode)
        schedulePreload()
        persistQueueState()
    }

    func toggleStopAfterCurrent() {
        engine.toggleStopAfterCurrent()
        schedulePreload()
        persistQueueState()
    }

    // MARK: - Transport internals

    private func pausePlayback() {
        player.pause()
        isPlaying = false
        flushVolume()
        persistPosition(force: true)
        updateNowPlaying()
    }

    private func resumePlayback() {
        guard engine.currentIndex.map({ engine.entries.indices.contains($0) }) ?? false else { return }
        if currentItem == nil {
            lastError = nil
            loadCurrentEntry(autoplay: true)
            return
        }
        if duration > 0, position >= duration - 0.05 {
            performSeek(to: 0, updateInfo: false, persist: false)
        }
        activateAudioSession()
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    private func startTrack(at index: Int, autoplay: Bool) {
        guard engine.entries.indices.contains(index) else { return }
        engine.playEntry(at: index)
        loadCurrentEntry(autoplay: autoplay)
    }

    /// Loads the engine's current entry into the AVPlayer. Reuses a preloaded
    /// item when the index and entry identity still match.
    private func loadCurrentEntry(autoplay: Bool, startPosition: Double? = nil) {
        guard let index = engine.currentIndex, engine.entries.indices.contains(index) else { return }
        let entry = engine.entries[index]

        generation &+= 1
        let gen = generation
        seekSequence &+= 1
        removeItemObservers()
        isSeeking = startPosition != nil
        pendingSeek = startPosition
        if startPosition == nil {
            resumeAfterPendingSeek = false
        }
        position = max(0, startPosition ?? 0)
        duration = entry.track.duration > 0 ? entry.track.duration : 0
        lastError = nil

        let item: AVPlayerItem
        if let preloaded = preloadedItem, preloadedIndex == index, preloadedEntryID == entry.entryID {
            item = preloaded
        } else if let url = mediaURL(for: entry.track) {
            item = AVPlayerItem(url: url)
        } else {
            preloadedItem = nil
            preloadedIndex = nil
            preloadedEntryID = nil
            currentItem = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            pendingSeek = nil
            resumeAfterPendingSeek = false
            isSeeking = false
            position = 0
            lastError = entry.track.isLocal
                ? "The audio file for this track is missing."
                : "This source is not available yet."
            schedulePreload()
            persistQueueState()
            return
        }

        preloadedItem = nil
        preloadedIndex = nil
        preloadedEntryID = nil
        currentItem = item
        player.replaceCurrentItem(with: item)
        installItemObservers(for: item, generation: gen)

        if autoplay {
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

        loadDuration(for: item, generation: gen, fallbackDuration: entry.track.duration)
        schedulePreload()
        persistQueueState()
    }

    private func loadDuration(for item: AVPlayerItem, generation gen: UInt64, fallbackDuration: Double) {
        Task { @MainActor [weak self, weak item] in
            var loaded: Double?
            if let item {
                do {
                    let time = try await item.asset.load(.duration)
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
                self.duration = loaded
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

    /// Preloads the AVPlayerItem that will play after the current entry. Reuses
    /// an existing preload when the upcoming index and entry identity still match.
    private func schedulePreload() {
        guard let next = engine.upcomingIndex(),
              engine.entries.indices.contains(next),
              next != engine.currentIndex else {
            preloadedItem = nil
            preloadedIndex = nil
            preloadedEntryID = nil
            return
        }
        let entry = engine.entries[next]
        if preloadedIndex == next, preloadedEntryID == entry.entryID, preloadedItem != nil {
            return
        }
        guard let url = mediaURL(for: entry.track) else {
            preloadedItem = nil
            preloadedIndex = nil
            preloadedEntryID = nil
            return
        }
        preloadedItem = AVPlayerItem(url: url)
        preloadedIndex = next
        preloadedEntryID = entry.entryID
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
    }

    private func handleItemDidPlayToEnd(itemID: ObjectIdentifier, generation gen: UInt64) {
        guard gen == generation,
              let current = currentItem,
              ObjectIdentifier(current) == itemID else { return }
        guard engine.currentIndex.map({ engine.entries.indices.contains($0) }) ?? false else { return }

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
            // End of queue with repeat off: pause at the end.
            player.pause()
            isPlaying = false
            flushVolume()
            persistPosition(force: true)
            updateNowPlaying()
        }
    }

    private func handleItemDidFail(itemID: ObjectIdentifier, generation gen: UInt64, message: String?) {
        guard gen == generation,
              let current = currentItem,
              ObjectIdentifier(current) == itemID else { return }
        let failureMessage = message ?? "Playback failed."
        lastError = failureMessage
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
            // Skip past the failed row and load the next one paused. Never
            // autoplay here: with repeat-all every broken file would loop.
            startTrack(at: nextIndex, autoplay: false)
            lastError = failureMessage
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
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        isPlaying = false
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
        if let itemDuration = currentItem?.duration {
            let value = itemDuration.seconds
            if value.isFinite && value > 0 {
                duration = value
            }
        }
        if isPlaying {
            persistPosition(force: false)
        }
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
                loadCurrentEntry(autoplay: true)
                return
            }
            if duration > 0, position >= duration - 0.05 {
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

        generation &+= 1
        seekSequence &+= 1
        removeItemObservers()
        rebuildPlayer()
        currentItem = nil
        preloadedItem = nil
        preloadedIndex = nil
        preloadedEntryID = nil
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        isPlaying = false
        lastPositionPersistDate = Date.distantPast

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
        let fresh = AVPlayer()
        fresh.actionAtItemEnd = .none
        fresh.volume = Float(volumeStorage)
        player = fresh
        installTimeObserver()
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
        generation &+= 1
        seekSequence &+= 1
        removeItemObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
        preloadedItem = nil
        preloadedIndex = nil
        preloadedEntryID = nil
        pendingSeek = nil
        resumeAfterPendingSeek = false
        isSeeking = false
        isPlaying = false
        position = 0
        duration = 0
        lastPositionPersistDate = Date.distantPast
    }

    // MARK: - Local file resolution

    private static func localRelativePath(for track: Track) -> String? {
        if let path = track.localPath, !path.isEmpty {
            return path
        }
        return Track.relativePath(fromLocalID: track.id)
    }

    private func mediaURL(for track: Track) -> URL? {
        guard track.isLocal, let relative = Self.localRelativePath(for: track) else { return nil }
        guard let url = LocalPaths.resolve(relativePath: relative, under: musicRoot) else {
            return nil
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Pass 1 plays local files only; providers (YouTube, SoundCloud, TIDAL,
    /// radio) are not implemented yet, so those entries are dropped on restore.
    private func isPlayableInPassOne(_ track: Track) -> Bool {
        mediaURL(for: track) != nil
    }
}
