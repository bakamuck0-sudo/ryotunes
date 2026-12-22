import Foundation
import MediaPlayer
import UIKit

/// Builds the dictionary written to `MPNowPlayingInfoCenter.nowPlayingInfo`.
/// Kept free of AVFoundation so the shape is easy to reason about and reuse.
enum NowPlayingInfoBuilder {
    static func info(
        track: Track,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        queueIndex: Int?,
        queueCount: Int,
        artwork: MPMediaItemArtwork?
    ) -> [String: Any] {
        let effectiveDuration = duration > 0 ? duration : max(0, track.duration)
        let safeElapsed = elapsed.isFinite ? max(0, elapsed) : 0
        let clampedElapsed = effectiveDuration > 0 ? min(safeElapsed, effectiveDuration) : safeElapsed

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artists.joined(separator: ", "),
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: effectiveDuration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clampedElapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let queueIndex {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queueIndex
        }
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queueCount
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        return info
    }
}

/// Loads artwork referenced by `Track.thumbnailURL` — http(s) URLs over the
/// network, file URLs and absolute POSIX paths from disk — and caches the
/// resulting `MPMediaItemArtwork`. Unreadable local artwork is remembered so
/// repeated now-playing updates never hammer the filesystem; remote failures
/// are treated as transient and left retryable on a later update. Disk reads,
/// network fetches and image decoding run off the main actor; the cache itself
/// is main-actor isolated (owned by PlaybackController).
@MainActor
final class NowPlayingArtworkCache {
    private var cache: [String: MPMediaItemArtwork] = [:]
    private var missing: Set<String> = []
    private var loading: Set<String> = []

    /// Upper bound on concurrent loads so rapid track changes cannot pile up
    /// an unbounded number of network requests.
    private static let maxConcurrentLoads = 8

    /// Returns cached artwork immediately. On a cache miss the bytes are
    /// loaded and decoded off the main actor; `onLoaded` runs on the main
    /// actor once artwork is available (never for known-missing local keys).
    func artwork(for track: Track, onLoaded: (@MainActor () -> Void)? = nil) -> MPMediaItemArtwork? {
        guard let thumbnail = track.thumbnailURL, !thumbnail.isEmpty else { return nil }
        if let cached = cache[thumbnail] { return cached }
        if missing.contains(thumbnail) || loading.contains(thumbnail) { return nil }
        guard loading.count < Self.maxConcurrentLoads else { return nil }

        if let remote = Self.remoteURL(from: thumbnail) {
            loading.insert(thumbnail)
            Task.detached(priority: .utility) { [weak self] in
                let image = await Self.fetchRemoteImage(remote)
                await self?.finishArtworkLoad(
                    thumbnail: thumbnail,
                    image: image,
                    onLoaded: onLoaded,
                    cacheFailure: false
                )
            }
            return nil
        }

        let url: URL
        if let parsed = URL(string: thumbnail), parsed.isFileURL {
            url = parsed
        } else if thumbnail.hasPrefix("/") {
            url = URL(fileURLWithPath: thumbnail)
        } else {
            missing.insert(thumbnail)
            return nil
        }

        loading.insert(thumbnail)
        Task.detached(priority: .utility) { [weak self] in
            let data = try? Data(contentsOf: url)
            let image = data.flatMap { UIImage(data: $0) }
            await self?.finishArtworkLoad(
                thumbnail: thumbnail,
                image: image,
                onLoaded: onLoaded,
                cacheFailure: true
            )
        }
        return nil
    }

    /// The URL for an http(s) thumbnail, or nil for file paths / plain paths.
    private static func remoteURL(from thumbnail: String) -> URL? {
        let lower = thumbnail.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        return URL(string: thumbnail)
    }

    /// Fetches and decodes remote artwork bytes off the main actor. Any
    /// failure (transport, non-2xx status, bad image data) returns nil.
    private nonisolated static func fetchRemoteImage(_ url: URL) async -> UIImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .returnCacheDataElseLoad
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return UIImage(data: data)
        } catch {
            return nil
        }
    }

    private func finishArtworkLoad(
        thumbnail: String,
        image: UIImage?,
        onLoaded: (@MainActor () -> Void)?,
        cacheFailure: Bool
    ) {
        loading.remove(thumbnail)
        guard let image else {
            // A local read/decode failure is permanent; a remote failure may be
            // transient (offline, timeout, 5xx), so leave it retryable instead
            // of hiding the artwork for the rest of the session.
            if cacheFailure {
                missing.insert(thumbnail)
            }
            return
        }
        cache[thumbnail] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        onLoaded?()
    }
}
