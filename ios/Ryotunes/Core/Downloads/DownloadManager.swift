import Foundation
import Observation

/// Short English copy for a failed download.
private func downloadErrorMessage(for error: Error) -> String {
    if let providerError = error as? ProviderError {
        return providerError.userMessage
    }
    if let urlError = error as? URLError {
        switch urlError.code {
        case .cancelled:
            return "Download cancelled."
        case .notConnectedToInternet, .networkConnectionLost, .timedOut,
             .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return "You seem to be offline. Check your connection and try again."
        default:
            return "The download failed. Try again."
        }
    }
    return "The download failed. Try again."
}

/// Outcome of one URLSession download task, delivered on the main actor.
private enum DownloadOutcome: Sendable {
    case success
    case cancelled
    case failure(String)
}

/// Per-job `URLSessionDataDelegate` that streams the response into the staging
/// file and reports progress/completion.
///
/// A data task (rather than a download task) is used so custom `URLProtocol`
/// stubs intercept the request reliably in tests; the bytes are written
/// directly into `downloadsRoot/.staging/` and moved to the final location by
/// `DownloadManager` on success. Delegate callbacks arrive on the session's
/// serial delegate queue; the manager hops to the main actor.
private final class DownloadJobDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {

    private let stagingURL: URL
    private let onProgress: @Sendable (Double) -> Void
    private let onComplete: @Sendable (DownloadOutcome) -> Void

    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var expectedBytes: Int64 = -1
    private var receivedBytes: Int64 = 0
    private var failureMessage: String?
    private var finished = false

    init(
        stagingURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void,
        onComplete: @escaping @Sendable (DownloadOutcome) -> Void
    ) {
        self.stagingURL = stagingURL
        self.onProgress = onProgress
        self.onComplete = onComplete
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.lock()
            failureMessage = "The download failed (HTTP \(http.statusCode))."
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(
            at: stagingURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        fileManager.createFile(atPath: stagingURL.path, contents: nil)
        let handle = try? FileHandle(forWritingTo: stagingURL)
        lock.lock()
        fileHandle = handle
        expectedBytes = response.expectedContentLength
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let handle = fileHandle
        receivedBytes += Int64(data.count)
        let expected = expectedBytes
        let received = receivedBytes
        lock.unlock()
        try? handle?.write(contentsOf: data)
        if expected > 0 {
            let progress = min(max(Double(received) / Double(expected), 0), 1)
            onProgress(progress)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let handle = fileHandle
        fileHandle = nil
        let storedFailure = failureMessage
        lock.unlock()
        try? handle?.close()

        if let storedFailure {
            try? FileManager.default.removeItem(at: stagingURL)
            onComplete(.failure(storedFailure))
            return
        }
        if let error {
            try? FileManager.default.removeItem(at: stagingURL)
            if let urlError = error as? URLError, urlError.code == .cancelled {
                onComplete(.cancelled)
            } else {
                onComplete(.failure(downloadErrorMessage(for: error)))
            }
            return
        }
        onComplete(.success)
    }
}

/// One queued job waiting for a concurrency slot.
private struct PendingDownload {
    let track: Track
    let token: UUID
}

/// One in-flight job (resolving its stream or transferring bytes). Only
/// touched on the main actor; the per-job `token` makes stale async callbacks
/// harmless after cancellation or removal.
private final class ActiveDownload {
    let token: UUID
    let track: Track
    var fileExtension: String = "m4a"
    var codec: String?
    var resolveTask: Task<Void, Never>?
    var urlSession: URLSession?
    var delegate: DownloadJobDelegate?
    var stagingURL: URL?
    var lastProgressAt: Date = .distantPast

    init(token: UUID, track: Track) {
        self.token = token
        self.track = track
    }
}

/// Downloads resolved progressive streams for offline playback.
///
/// Jobs are in-memory only: interrupted downloads are not resumed after a
/// relaunch and `downloadsRoot/.staging/` is emptied at init. Completed files
/// are moved to `downloadsRoot/<uuid>.<ext>` and recorded through
/// `DownloadStore`; at most two downloads run at once (FIFO queue).
@MainActor
@Observable
final class DownloadManager {

    /// Exact failure message for HLS-only streams (SoundCloud/Radio).
    static let hlsFailureMessage = "This track streams as HLS and can't be downloaded."

    /// Completed downloads, newest first (`DownloadStore.all()`).
    private(set) var items: [DownloadedTrack]

    private let store: DownloadStore
    private let resolve: @Sendable (Track) async throws -> StreamInfo
    private let session: URLSession
    private let downloadsRoot: URL
    private let stagingRoot: URL
    private let maxConcurrentDownloads = 2

    /// Per-track job state; `.downloaded` entries are seeded from `items` at
    /// init. Reading this from a SwiftUI body tracks state changes.
    private var states: [String: DownloadState] = [:]
    @ObservationIgnored private var activeJobs: [String: ActiveDownload] = [:]
    @ObservationIgnored private var pendingQueue: [PendingDownload] = []

    // MARK: - Init

    init(
        store: DownloadStore,
        resolve: @escaping @Sendable (Track) async throws -> StreamInfo,
        session: URLSession = .shared,
        downloadsRoot: URL = LocalPaths.downloadsRoot
    ) {
        self.store = store
        self.resolve = resolve
        self.session = session
        self.downloadsRoot = downloadsRoot
        self.stagingRoot = downloadsRoot.appendingPathComponent(".staging", isDirectory: true)

        let loaded = store.all()
        self.items = loaded
        var seeded: [String: DownloadState] = [:]
        for item in loaded {
            seeded[item.track.id] = .downloaded
        }
        self.states = seeded

        // Make sure the directories exist, mark the root excluded from backup
        // and drop any partial files left by an interrupted previous launch.
        // Finalized downloads are left untouched.
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        LocalPaths.excludeFromBackup(downloadsRoot)
        try? fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        Self.clearContents(of: stagingRoot, fileManager: fileManager)
    }

    // MARK: - State

    func state(for trackID: String) -> DownloadState {
        states[trackID] ?? .none
    }

    /// True when `track` is a remote track that may be downloaded: not a local
    /// file, not a radio stream, and not a `RYOTUNES_RADIO:` station id.
    nonisolated static func isDownloadable(_ track: Track) -> Bool {
        if track.isLocal { return false }
        if track.source == .radio { return false }
        if track.id.hasPrefix("RYOTUNES_RADIO:") { return false }
        return true
    }

    // MARK: - Enqueue / cancel

    /// Starts (or queues) a download for `track`. Ignored when the track is not
    /// downloadable, already downloaded, or already queued/downloading. A
    /// previously failed track may be retried.
    func enqueue(_ track: Track) {
        guard Self.isDownloadable(track) else { return }
        let trackID = track.id
        switch state(for: trackID) {
        case .queued, .downloading, .downloaded:
            return
        case .failed, .none:
            break
        }
        if store.record(for: trackID) != nil {
            states[trackID] = .downloaded
            return
        }
        states[trackID] = .queued
        pendingQueue.append(PendingDownload(track: track, token: UUID()))
        pumpQueue()
    }

    /// Cancels a queued or active download, deletes its staging file and
    /// resets the state to `.none`. Cancelling an already downloaded (or
    /// failed/idle) track is a no-op.
    func cancel(_ trackID: String) {
        if let index = pendingQueue.firstIndex(where: { $0.track.id == trackID }) {
            pendingQueue.remove(at: index)
            states[trackID] = .none
            return
        }
        guard let job = activeJobs.removeValue(forKey: trackID) else { return }
        job.resolveTask?.cancel()
        job.resolveTask = nil
        job.urlSession?.invalidateAndCancel()
        job.urlSession = nil
        job.delegate = nil
        if let stagingURL = job.stagingURL {
            try? FileManager.default.removeItem(at: stagingURL)
        }
        states[trackID] = .none
        pumpQueue()
    }

    // MARK: - Removal

    /// Removes a download: cancels any pending/active job for it, deletes the
    /// finalized file under `downloadsRoot`, deletes the DB row and clears its
    /// state.
    func remove(_ trackID: String) throws {
        if let index = pendingQueue.firstIndex(where: { $0.track.id == trackID }) {
            pendingQueue.remove(at: index)
        }
        if let job = activeJobs.removeValue(forKey: trackID) {
            job.resolveTask?.cancel()
            job.resolveTask = nil
            job.urlSession?.invalidateAndCancel()
            job.urlSession = nil
            job.delegate = nil
            if let stagingURL = job.stagingURL {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }
        if let record = store.record(for: trackID),
           let url = LocalPaths.resolve(relativePath: record.filePath, under: downloadsRoot),
           FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try store.delete(trackID: trackID)
        states.removeValue(forKey: trackID)
        items = store.all()
        pumpQueue()
    }

    /// Removes every download: cancels all active jobs, clears the pending
    /// queue, deletes every entry inside `downloadsRoot` (finalized files and
    /// the `.staging` directory, which is recreated empty), deletes all DB rows
    /// and clears states/items. `downloadsRoot` itself is kept.
    func removeAll() throws {
        pendingQueue.removeAll()
        for (_, job) in activeJobs {
            job.resolveTask?.cancel()
            job.resolveTask = nil
            job.urlSession?.invalidateAndCancel()
            job.urlSession = nil
            job.delegate = nil
        }
        activeJobs.removeAll()

        let fileManager = FileManager.default
        if let contents = try? fileManager.contentsOfDirectory(
            at: downloadsRoot,
            includingPropertiesForKeys: nil
        ) {
            for url in contents {
                try? fileManager.removeItem(at: url)
            }
        }
        try? fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        Self.clearContents(of: stagingRoot, fileManager: fileManager)

        try store.deleteAll()
        states.removeAll()
        items = store.all()
    }

    // MARK: - Queue

    private func pumpQueue() {
        while activeJobs.count < maxConcurrentDownloads, !pendingQueue.isEmpty {
            let pending = pendingQueue.removeFirst()
            start(pending)
        }
    }

    private func start(_ pending: PendingDownload) {
        let track = pending.track
        let token = pending.token
        let job = ActiveDownload(token: token, track: track)
        activeJobs[track.id] = job
        job.resolveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let stream = try await self.resolve(track)
                try Task.checkCancellation()
                self.beginDownload(trackID: track.id, token: token, stream: stream)
            } catch is CancellationError {
                self.handleCancellation(trackID: track.id, token: token)
            } catch {
                self.failJob(
                    trackID: track.id,
                    token: token,
                    message: downloadErrorMessage(for: error)
                )
            }
        }
    }

    private func handleCancellation(trackID: String, token: UUID) {
        guard let job = activeJobs[trackID], job.token == token else { return }
        activeJobs.removeValue(forKey: trackID)
        job.urlSession?.invalidateAndCancel()
        job.urlSession = nil
        job.delegate = nil
        if let stagingURL = job.stagingURL {
            try? FileManager.default.removeItem(at: stagingURL)
        }
        if states[trackID] != .downloaded {
            states[trackID] = .none
        }
        pumpQueue()
    }

    // MARK: - Transfer

    private func beginDownload(trackID: String, token: UUID, stream: StreamInfo) {
        guard let job = activeJobs[trackID], job.token == token else { return }
        if Self.isHLS(stream) {
            failJob(trackID: trackID, token: token, message: Self.hlsFailureMessage)
            return
        }
        job.fileExtension = Self.fileExtension(for: stream)
        job.codec = stream.codec

        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stagingURL = stagingRoot.appendingPathComponent(
            "\(token.uuidString).part",
            isDirectory: false
        )
        job.stagingURL = stagingURL

        var request = URLRequest(url: stream.url)
        for (name, value) in stream.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let onProgress: @Sendable (Double) -> Void = { [weak self] progress in
            Task { @MainActor in
                self?.handleProgress(trackID: trackID, token: token, progress: progress)
            }
        }
        let onComplete: @Sendable (DownloadOutcome) -> Void = { [weak self] outcome in
            Task { @MainActor in
                self?.handleCompletion(trackID: trackID, token: token, outcome: outcome)
            }
        }
        let delegate = DownloadJobDelegate(
            stagingURL: stagingURL,
            onProgress: onProgress,
            onComplete: onComplete
        )
        // Derive the per-job session from the injected session's configuration
        // so test `URLProtocol` stubs (registered in `protocolClasses`) keep
        // intercepting requests.
        let downloadSession = URLSession(
            configuration: session.configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        job.delegate = delegate
        job.urlSession = downloadSession
        states[trackID] = .downloading(progress: 0)
        downloadSession.dataTask(with: request).resume()
    }

    private func handleProgress(trackID: String, token: UUID, progress: Double) {
        guard let job = activeJobs[trackID], job.token == token else { return }
        let finite = progress.isFinite ? progress : 0
        let clamped = min(max(finite, 0), 1)
        let now = Date()
        // Throttle SwiftUI updates to ~10 Hz; always let completion through.
        if clamped < 1, now.timeIntervalSince(job.lastProgressAt) < 0.1 {
            return
        }
        job.lastProgressAt = now
        states[trackID] = .downloading(progress: clamped)
    }

    private func handleCompletion(trackID: String, token: UUID, outcome: DownloadOutcome) {
        guard let job = activeJobs[trackID], job.token == token else { return }
        job.resolveTask?.cancel()
        job.resolveTask = nil
        job.urlSession?.finishTasksAndInvalidate()
        job.urlSession = nil
        job.delegate = nil
        let stagingURL = job.stagingURL
        let fileManager = FileManager.default

        switch outcome {
        case .cancelled:
            if let stagingURL { try? fileManager.removeItem(at: stagingURL) }
            activeJobs.removeValue(forKey: trackID)
            states[trackID] = .none
            pumpQueue()

        case .failure(let message):
            if let stagingURL { try? fileManager.removeItem(at: stagingURL) }
            activeJobs.removeValue(forKey: trackID)
            states[trackID] = .failed(message)
            DiagLog.shared.warn(source: "downloads", target: trackID, message)
            pumpQueue()

        case .success:
            guard let stagingURL, fileManager.fileExists(atPath: stagingURL.path) else {
                activeJobs.removeValue(forKey: trackID)
                states[trackID] = .failed("The download did not produce a file.")
                DiagLog.shared.warn(
                    source: "downloads",
                    target: trackID,
                    "The download did not produce a file."
                )
                pumpQueue()
                return
            }
            let relativePath = "\(UUID().uuidString).\(job.fileExtension)"
            let destination = downloadsRoot.appendingPathComponent(relativePath, isDirectory: false)
            do {
                try fileManager.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: destination.path) {
                    try? fileManager.removeItem(at: destination)
                }
                try fileManager.moveItem(at: stagingURL, to: destination)
                LocalPaths.excludeFromBackup(destination)
                let fileSize = Self.fileSize(of: destination)
                do {
                    try store.save(
                        track: job.track,
                        relativePath: relativePath,
                        fileSize: fileSize,
                        codec: job.codec,
                        createdAt: Date()
                    )
                } catch {
                    try? fileManager.removeItem(at: destination)
                    throw error
                }
                activeJobs.removeValue(forKey: trackID)
                states[trackID] = .downloaded
                items = store.all()
                pumpQueue()
            } catch {
                try? fileManager.removeItem(at: stagingURL)
                activeJobs.removeValue(forKey: trackID)
                states[trackID] = .failed("The download could not be saved.")
                DiagLog.shared.warn(
                    source: "downloads",
                    target: trackID,
                    "The download could not be saved."
                )
                pumpQueue()
            }
        }
    }

    private func failJob(trackID: String, token: UUID, message: String) {
        guard let job = activeJobs[trackID], job.token == token else { return }
        job.resolveTask?.cancel()
        job.resolveTask = nil
        job.urlSession?.invalidateAndCancel()
        job.urlSession = nil
        job.delegate = nil
        if let stagingURL = job.stagingURL {
            try? FileManager.default.removeItem(at: stagingURL)
        }
        activeJobs.removeValue(forKey: trackID)
        states[trackID] = .failed(message)
        DiagLog.shared.warn(source: "downloads", target: trackID, message)
        pumpQueue()
    }

    // MARK: - Stream helpers

    /// True when the resolved stream is an HLS playlist (not downloadable this
    /// pass): `.m3u8` URL path extension, an HLS codec hint, or an HLS
    /// `format`/`protocol`/`type`/`ext` query hint.
    private static func isHLS(_ stream: StreamInfo) -> Bool {
        if stream.url.pathExtension.lowercased() == "m3u8" {
            return true
        }
        if let codec = stream.codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !codec.isEmpty {
            if codec == "hls" || codec.contains("m3u8") {
                return true
            }
        }
        let queryItems = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for item in queryItems {
            let name = item.name.lowercased()
            guard name == "format" || name == "protocol" || name == "type" || name == "ext" else {
                continue
            }
            if let value = item.value?.lowercased(),
               value == "hls" || value.contains("m3u8") {
                return true
            }
        }
        return false
    }

    /// Final file extension: `flac`/`mp3`/`opus`/`m4a` from `StreamInfo.codec`
    /// (`aac`/`m4a`/`mp4`/`mp4a` map to `m4a`), else the URL path extension
    /// when it is one of those four, else `m4a`.
    private static func fileExtension(for stream: StreamInfo) -> String {
        let allowed: Set<String> = ["flac", "mp3", "opus", "m4a"]
        if let rawCodec = stream.codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawCodec.isEmpty {
            switch rawCodec {
            case "flac": return "flac"
            case "mp3": return "mp3"
            case "opus": return "opus"
            case "aac", "m4a", "mp4", "mp4a": return "m4a"
            default: break
            }
        }
        let urlExtension = stream.url.pathExtension.lowercased()
        if allowed.contains(urlExtension) {
            return urlExtension
        }
        return "m4a"
    }

    private static func fileSize(of url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize {
            return Int64(size)
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let number = attributes[.size] as? NSNumber {
            return number.int64Value
        }
        return 0
    }

    private static func clearContents(of directory: URL, fileManager: FileManager) {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for item in contents {
            try? fileManager.removeItem(at: item)
        }
    }
}
