import Foundation

// MARK: - Errors

/// Typed failures the provider layer and the playback queue act on.
/// Mirrors the Go `provider.Err*` sentinels (see `internal/provider/provider.go`).
enum ProviderError: Error, Equatable, Sendable {
    /// The account must sign in before this works; the queue halts on it
    /// instead of skipping.
    case signInRequired
    /// The item exists but cannot be played or fetched (region, DRM, removed);
    /// the queue skips it.
    case unavailable
    /// The id does not exist at the provider.
    case notFound
    /// This provider has no such feature.
    case unsupported
    /// The service could not be reached. The queue holds and retries on it
    /// even when the cause is not a network error, like a 5xx.
    case offline
    /// The service answered with a non-success HTTP status.
    case http(Int)
    /// The service sent a response that could not be decoded.
    case decoding(String)

    /// Short English copy for UI.
    var userMessage: String {
        switch self {
        case .signInRequired:
            return "Sign in to your account to do that."
        case .unavailable:
            return "This track isn't available to play."
        case .notFound:
            return "That item couldn't be found."
        case .unsupported:
            return "This provider doesn't support that."
        case .offline:
            return "You seem to be offline. Check your connection and try again."
        case .http(let status):
            return "The service answered with an error (\(status))."
        case .decoding:
            return "The service sent a response Ryotunes couldn't read."
        }
    }
}

// MARK: - Streams

/// Everything the player needs to start playing a resolved track.
struct StreamInfo: Sendable, Equatable {
    let url: URL
    /// Extra HTTP headers (usually empty).
    let headers: [String: String]
    /// "aac", "mp3", "opus", "flac", ...
    let codec: String?
    let expiresAt: Date?
    /// Provider-reported integrated loudness in LUFS (YouTube `loudnessDb`);
    /// nil when unknown or zero.
    let loudnessDB: Double?

    init(
        url: URL,
        headers: [String: String] = [:],
        codec: String? = nil,
        expiresAt: Date? = nil,
        loudnessDB: Double? = nil
    ) {
        self.url = url
        self.headers = headers
        self.codec = codec
        self.expiresAt = expiresAt
        self.loudnessDB = loudnessDB
    }
}

// MARK: - Search

enum SearchKind: String, Sendable, CaseIterable, Identifiable {
    case tracks, albums, playlists, artists

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tracks: return "Tracks"
        case .albums: return "Albums"
        case .playlists: return "Playlists"
        case .artists: return "Artists"
        }
    }
}

struct SearchPage: Sendable, Equatable {
    let tracks: [Track]
    /// Browse cards for card search kinds (`.albums`, `.artists`, `.playlists`).
    let items: [BrowseItem]
    /// Opaque continuation token for `searchMore(_:)`.
    let next: String?

    init(tracks: [Track] = [], items: [BrowseItem] = [], next: String? = nil) {
        self.tracks = tracks
        self.items = items
        self.next = next
    }
}

// MARK: - Browse

enum BrowseItemKind: String, Codable, Sendable {
    case song, album, playlist, artist, station
}

struct BrowseItem: Identifiable, Hashable, Codable, Sendable {
    let id: String                    // provider-qualified id
    let kind: BrowseItemKind
    let title: String
    let subtitle: String?             // "Artist", "12 tracks", ...
    let thumbnailURL: URL?
    let provider: ProviderID
}

struct Shelf: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let items: [BrowseItem]
}

struct PlaylistPage: Sendable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let thumbnailURL: URL?
    let tracks: [Track]
}

struct ArtistPage: Sendable, Equatable {
    let id: String
    let name: String
    let thumbnailURL: URL?
    let topTracks: [Track]
    let albums: [BrowseItem]
    let playlists: [BrowseItem]
}

struct LibrarySnapshot: Sendable, Equatable {
    let likedTracks: [Track]
    let playlists: [BrowseItem]
    let albums: [BrowseItem]
    let artists: [BrowseItem]

    static let empty = LibrarySnapshot(likedTracks: [], playlists: [], albums: [], artists: [])
}

// MARK: - Provider protocol

/// One music source. A provider turns ids into model values and streams; it
/// never touches the player or the store (mirrors Go `provider.Provider`,
/// trimmed to what the iOS app uses).
protocol MusicProvider: Sendable {
    var id: ProviderID { get }

    /// Search kinds this provider can return, in display order.
    var supportedSearchKinds: [SearchKind] { get }

    func home() async throws -> [Shelf]
    func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage
    func searchMore(_ token: String) async throws -> SearchPage
    func track(id: String) async throws -> Track
    func playlist(id: String) async throws -> PlaylistPage
    func artist(id: String) async throws -> ArtistPage
    func related(trackID: String) async throws -> [Track]
    func resolveStream(_ track: Track) async throws -> StreamInfo
    func library() async throws -> LibrarySnapshot
    func rate(trackID: String, rating: Rating) async throws
}

extension MusicProvider {
    /// Default: providers that only implement track search.
    var supportedSearchKinds: [SearchKind] { [.tracks] }

    /// Convenience: first page of 20 results.
    func search(_ query: String, kind: SearchKind) async throws -> SearchPage {
        try await search(query, kind: kind, offset: 0, limit: 20)
    }
}

// MARK: - Capability protocols (pass 8)

/// Failures of playlist edits (mirrors Go `internal/provider/provider.go`
/// edit errors).
enum PlaylistEditError: Error, Equatable, Sendable, LocalizedError {
    /// "This track is already in the playlist."
    case duplicate
    /// "The playlist could not be changed."
    case failed

    var errorDescription: String? {
        switch self {
        case .duplicate:
            return "This track is already in the playlist."
        case .failed:
            return "The playlist could not be changed."
        }
    }
}

/// Providers that can edit an account playlist.
protocol PlaylistEditor: Sendable {
    func createPlaylist(title: String) async throws -> String
    func addToPlaylist(playlistID: String, trackID: String) async throws
    func removeFromPlaylist(playlistID: String, trackID: String, setVideoID: String) async throws
}

/// Providers that can save or remove an album from the account library.
protocol AlbumSaver: Sendable {
    func setAlbumSaved(albumID: String, saved: Bool) async throws
}

/// Providers that can start a radio/mix from a track.
protocol RadioStarter: Sendable {
    func startRadio(trackID: String) async throws -> [Track]
}

/// Providers that can fetch lyrics for a track. `nil` means none found.
protocol Lyricist: Sendable {
    func lyrics(for track: Track) async throws -> Lyrics?
}

/// Providers that offer search query suggestions.
protocol Suggesting: Sendable {
    func suggest(_ query: String) async throws -> [String]
}

// MARK: - Registry

/// Immutable registry of the configured catalogue providers.
final class ProviderRegistry: Sendable {
    /// Registered providers keyed by their id. Immutable after `init`.
    let providers: [ProviderID: any MusicProvider]

    init(providers: [any MusicProvider]) {
        var map: [ProviderID: any MusicProvider] = [:]
        for provider in providers {
            map[provider.id] = provider
        }
        self.providers = map
    }

    func provider(for id: ProviderID) -> (any MusicProvider)? {
        providers[id]
    }

    func provider(forTrack track: Track) -> (any MusicProvider)? {
        providers[track.source]
    }

    func resolveStream(for track: Track) async throws -> StreamInfo {
        guard let provider = provider(forTrack: track) else {
            throw ProviderError.unsupported
        }
        return try await provider.resolveStream(track)
    }

    /// Registered providers in stable display order: soundcloud, youtube, tidal, radio.
    var available: [any MusicProvider] {
        let order: [ProviderID] = [.soundcloud, .youtube, .tidal, .radio]
        return order.compactMap { (id: ProviderID) -> (any MusicProvider)? in providers[id] }
    }
}
