import Foundation

/// Errors thrown while saving the current queue as a playlist.
enum QueuePlaylistError: Error, LocalizedError, Equatable, Sendable {
    /// "There is nothing in the queue to save."
    case emptyQueue

    var errorDescription: String? {
        switch self {
        case .emptyQueue:
            return "There is nothing in the queue to save."
        }
    }
}

/// Outcome of saving the queue as a playlist: the normalized title, the created
/// playlist id (prefixed `"VL"` for YouTube Music), a short destination label
/// for the UI, and whether the playlist lives on the device.
struct QueuePlaylistSaveResult: Equatable, Sendable {
    let title: String
    let playlistID: String
    let destination: String
    let isDevicePlaylist: Bool
}

/// Saves a list of queue tracks as either a YouTube Music account playlist
/// (when signed in, the provider can edit playlists and every track is from
/// YouTube) or a device playlist in `PlaylistStore` (everything else).
enum QueuePlaylistSaver {

    static let defaultTitle = "Queue"
    static let maxTitleLength = 150

    /// Normalizes the playlist title: trims whitespace, defaults an empty title
    /// to `"Queue"`, and truncates to 150 characters.
    static func normalizedTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? defaultTitle : trimmed
        return String(base.prefix(maxTitleLength))
    }

    @MainActor
    static func save(
        tracks: [Track],
        title: String,
        provider: (any MusicProvider)?,
        signedIn: Bool,
        playlists: PlaylistStore
    ) async throws -> QueuePlaylistSaveResult {
        guard !tracks.isEmpty else { throw QueuePlaylistError.emptyQueue }
        let normalized = normalizedTitle(title)

        if signedIn,
           let provider = provider,
           let editor = provider as? any PlaylistEditor,
           tracks.allSatisfy({ $0.source == .youtube }) {
            let rawID = try await editor.createPlaylist(title: normalized)
            for track in tracks {
                try await editor.addToPlaylist(playlistID: rawID, trackID: track.id)
            }
            return QueuePlaylistSaveResult(
                title: normalized,
                playlistID: "VL" + rawID,
                destination: "YouTube Music",
                isDevicePlaylist: false
            )
        }

        let playlist = try playlists.create(title: normalized)
        for track in tracks {
            try playlists.add(track, to: playlist.id)
        }
        return QueuePlaylistSaveResult(
            title: playlist.title,
            playlistID: playlist.id,
            destination: "On this iPhone",
            isDevicePlaylist: true
        )
    }
}
