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

/// Loads local artwork referenced by `Track.thumbnailURL` when it is a file URL
/// (or an absolute POSIX path) and caches the resulting `MPMediaItemArtwork`.
/// Missing or unreadable artwork is remembered so repeated now-playing updates
/// never hammer the filesystem. Disk reads and image decoding run off the main
/// actor; the cache itself is main-actor isolated (owned by PlaybackController).
@MainActor
final class NowPlayingArtworkCache {
    private var cache: [String: MPMediaItemArtwork] = [:]
    private var missing: Set<String> = []
    private var loading: Set<String> = []

    /// Returns cached artwork immediately. On a cache miss for a file candidate
    /// the data is read and decoded off the main actor; `onLoaded` runs on the
    /// main actor once artwork is available (never for known-missing keys).
    func artwork(for track: Track, onLoaded: (@MainActor () -> Void)? = nil) -> MPMediaItemArtwork? {
        guard let thumbnail = track.thumbnailURL, !thumbnail.isEmpty else { return nil }
        if let cached = cache[thumbnail] { return cached }
        if missing.contains(thumbnail) || loading.contains(thumbnail) { return nil }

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
            await self?.finishArtworkLoad(thumbnail: thumbnail, image: image, onLoaded: onLoaded)
        }
        return nil
    }

    private func finishArtworkLoad(
        thumbnail: String,
        image: UIImage?,
        onLoaded: (@MainActor () -> Void)?
    ) {
        loading.remove(thumbnail)
        guard let image else {
            missing.insert(thumbnail)
            return
        }
        cache[thumbnail] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        onLoaded?()
    }
}
