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
/// never hammer the filesystem. Main-actor use only (owned by PlaybackController).
final class NowPlayingArtworkCache {
    private var cache: [String: MPMediaItemArtwork] = [:]
    private var missing: Set<String> = []

    func artwork(for track: Track) -> MPMediaItemArtwork? {
        guard let thumbnail = track.thumbnailURL, !thumbnail.isEmpty else { return nil }
        if let cached = cache[thumbnail] { return cached }
        if missing.contains(thumbnail) { return nil }

        let url: URL
        if let parsed = URL(string: thumbnail), parsed.isFileURL {
            url = parsed
        } else if thumbnail.hasPrefix("/") {
            url = URL(fileURLWithPath: thumbnail)
        } else {
            missing.insert(thumbnail)
            return nil
        }

        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            missing.insert(thumbnail)
            return nil
        }
        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        cache[thumbnail] = artwork
        return artwork
    }
}
