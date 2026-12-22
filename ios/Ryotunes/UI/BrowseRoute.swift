import SwiftUI
import Foundation

/// Where a browse card leads inside a browse stack (Home's or the Library's).
/// The fallback title and cover travel with the route so the detail page can
/// show its head before the provider answers.
enum BrowseRoute: Hashable {
    case playlist(provider: ProviderID, id: String, title: String, thumbnailURL: URL?, isAlbum: Bool)
    case artist(provider: ProviderID, id: String, title: String, thumbnailURL: URL?)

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
/// page, or an artist page whose album and playlist cards route back through
/// `onOpen`. The system navigation bar is hidden so the page's own
/// `LithicDetailBar` is its only chrome. Shared by Home's stack and the
/// Library's stack so both push the same pages with the same behaviour.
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
        }
    }
}
