import Foundation

/// Resolves a `Track` to a playable stream and answers whether a track can be
/// played at all. This is the pass-2 seam between `PlaybackController` and the
/// provider layer (`Core/Providers`): `PlaybackController` never talks to a
/// provider directly, it only calls the two closures below.
///
/// Both closures are `@Sendable` and only capture `Sendable` values (a
/// `musicRoot` URL, a `ProviderRegistry`), so the resolver can be built on the
/// main actor and used from the async resolve tasks in the playback controller.
struct TrackStreamResolver: Sendable {
    /// Produces a fresh playable stream for `track`. Throws `ProviderError`
    /// (or any other error) when the track cannot be resolved.
    let resolve: @Sendable (Track) async throws -> StreamInfo

    /// True when `track` can be loaded by this resolver. Used by `restore()`
    /// to decide which persisted queue entries survive a relaunch.
    let canPlay: @Sendable (Track) -> Bool

    /// Local files only: resolves `Track.localPath` (or a `LOCAL:<relPath>` id)
    /// under `musicRoot` and verifies the file exists. Missing files throw
    /// `ProviderError.unavailable`; `canPlay` is `local && file exists`.
    static func localOnly(musicRoot: URL) -> TrackStreamResolver {
        TrackStreamResolver(
            resolve: { track in
                guard let url = TrackStreamResolver.localFileURL(for: track, musicRoot: musicRoot) else {
                    throw ProviderError.unavailable
                }
                return StreamInfo(url: url, headers: [:], codec: nil, expiresAt: nil)
            },
            canPlay: { track in
                TrackStreamResolver.localFileURL(for: track, musicRoot: musicRoot) != nil
            }
        )
    }

    // MARK: - Local file helpers

    /// Resolves a local track to an existing file URL under `musicRoot`, or
    /// `nil` when the track is not local, its relative path is invalid/escapes
    /// `musicRoot`, or the file is missing.
    static func localFileURL(for track: Track, musicRoot: URL) -> URL? {
        guard track.isLocal, let relative = localRelativePath(for: track) else { return nil }
        guard let url = LocalPaths.resolve(relativePath: relative, under: musicRoot) else {
            return nil
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Relative path for a local track: `localPath` when present, otherwise the
    /// suffix of a `LOCAL:<relPath>` id.
    static func localRelativePath(for track: Track) -> String? {
        if let path = track.localPath, !path.isEmpty {
            return path
        }
        return Track.relativePath(fromLocalID: track.id)
    }
}
