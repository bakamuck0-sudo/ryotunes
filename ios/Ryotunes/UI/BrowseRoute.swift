import Foundation

/// Where a browse card leads inside the Home stack. The fallback title and
/// cover travel with the route so the detail page can show its head before the
/// provider answers.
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
