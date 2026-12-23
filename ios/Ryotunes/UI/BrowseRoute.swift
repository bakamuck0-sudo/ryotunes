import SwiftUI
import Foundation

/// Where a browse card leads inside a browse stack (Home's or the Library's).
/// The fallback title and cover travel with the route so the detail page can
/// show its head before the provider answers. Device playlists and the
/// history-backed smart playlists live only in the Library's stack (pass 6).
enum BrowseRoute: Hashable {
    case playlist(provider: ProviderID, id: String, title: String, thumbnailURL: URL?, isAlbum: Bool)
    case artist(provider: ProviderID, id: String, title: String, thumbnailURL: URL?)
    case localPlaylist(id: String, title: String)
    case smartPlaylist(id: String, title: String)
    case recap

    init?(item: BrowseItem) {
        switch item.kind {
        case .album:
            self = .playlist(
                provider: item.provider,
                id: item.id,
                title: item.title,
                thumbnailURL: item.thumbnailURL,
                isAlbum: true
            )
        case .playlist:
            self = .playlist(
                provider: item.provider,
                id: item.id,
                title: item.title,
                thumbnailURL: item.thumbnailURL,
                isAlbum: false
            )
        case .artist:
            self = .artist(
                provider: item.provider,
                id: item.id,
                title: item.title,
                thumbnailURL: item.thumbnailURL
            )
        case .song, .station:
            return nil
        }
    }
}

/// The page a `BrowseRoute` pushes inside a browse stack: a playlist or album
/// page, an artist page whose album and playlist cards route back through
/// `onOpen`, a device playlist page or a smart playlist page. The system
/// navigation bar is hidden so the page's own `LithicDetailBar` is its only
/// chrome. Shared by Home's stack and the Library's stack so both push the
/// same pages with the same behaviour.
struct BrowseDestinationView: View {
    let route: BrowseRoute
    let onOpen: (BrowseItem) -> Void

    var body: some View {
        switch route {
        case .playlist(let provider, let id, let title, let thumbnailURL, let isAlbum):
            PlaylistDetailView(
                providerID: provider,
                playlistID: id,
                fallbackTitle: title,
                fallbackThumbnail: thumbnailURL,
                isAlbum: isAlbum
            )
            .toolbar(.hidden, for: .navigationBar)
        case .artist(let provider, let id, let title, let thumbnailURL):
            ArtistDetailView(
                providerID: provider,
                artistID: id,
                fallbackName: title,
                fallbackThumbnail: thumbnailURL,
                onOpen: onOpen
            )
            .toolbar(.hidden, for: .navigationBar)
        case .localPlaylist(let id, _):
            LocalPlaylistDetailView(playlistID: id)
                .toolbar(.hidden, for: .navigationBar)
        case .smartPlaylist(let id, let title):
            SmartPlaylistView(smartID: id, title: title)
                .toolbar(.hidden, for: .navigationBar)
        case .recap:
            RecapView()
                .toolbar(.hidden, for: .navigationBar)
        }
    }
}
