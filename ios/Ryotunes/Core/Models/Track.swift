import Foundation

/// Catalogue source of a track. Contract type (see ios/ARCHITECTURE.md).
enum ProviderID: String, Codable, Sendable, CaseIterable {
    case youtube
    case soundcloud
    case tidal
    case spotify
    case local
    case radio
}

/// User rating of a track. Contract type (see ios/ARCHITECTURE.md).
enum Rating: String, Codable, Sendable, CaseIterable {
    case none
    case liked
    case disliked
}

/// A playable track. Contract type (see ios/ARCHITECTURE.md); the stored
/// properties are the persistence/queue wire shape and must not be renamed.
///
/// Local files use `source == .local`, `localPath` = POSIX path relative to
/// `LocalPaths.musicRoot`, and `id == "LOCAL:<localPath>"`.
struct Track: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var artists: [String]
    var artistID: String?
    var album: String
    var albumID: String?
    var duration: Double           // seconds
    var thumbnailURL: String?
    var rating: Rating
    var trackNumber: Int?
    var discNumber: Int?
    var source: ProviderID
    var localPath: String?         // relative path under musicRoot, local only
    var setVideoID: String? = nil  // YouTube playlist row identity (pass 8)

    /// Memberwise initialiser with defaults for everything except `id`,
    /// `title`, and `source`.
    init(
        id: String,
        title: String,
        artists: [String] = [],
        artistID: String? = nil,
        album: String = "",
        albumID: String? = nil,
        duration: Double = 0,
        thumbnailURL: String? = nil,
        rating: Rating = .none,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        source: ProviderID,
        localPath: String? = nil,
        setVideoID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.artistID = artistID
        self.album = album
        self.albumID = albumID
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.rating = rating
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.source = source
        self.localPath = localPath
        self.setVideoID = setVideoID
    }

    // MARK: - Local id helpers

    /// Prefix for ids of tracks backed by a file in `LocalPaths.musicRoot`.
    static let localIDPrefix = "LOCAL:"

    /// Builds the canonical local track id for a POSIX path relative to
    /// `musicRoot`, e.g. `"LOCAL:Album/01 Song.m4a"`.
    static func localID(relativePath: String) -> String {
        localIDPrefix + relativePath
    }

    /// Extracts the relative path from a `LOCAL:<relPath>` id, or `nil` when
    /// `id` is not a local track id.
    static func relativePath(fromLocalID id: String) -> String? {
        guard id.hasPrefix(localIDPrefix) else { return nil }
        let path = String(id.dropFirst(localIDPrefix.count))
        return path.isEmpty ? nil : path
    }

    /// True for tracks backed by an imported file under `musicRoot`.
    var isLocal: Bool {
        source == .local
    }
}
