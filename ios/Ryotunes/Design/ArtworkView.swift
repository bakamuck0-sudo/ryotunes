import SwiftUI
import UIKit

// MARK: - Source

/// Where a cover lives: a file on this iPhone (imported artwork) or a remote
/// URL for providers that arrive later.
enum ArtworkSource: Equatable {
    case local(URL)
    case remote(URL)

    var cacheKey: String {
        switch self {
        case .local(let url): return "file:" + url.path
        case .remote(let url): return "remote:" + url.absoluteString
        }
    }

    /// Resolves a track's `thumbnailURL`: http(s) links load remotely, file
    /// URLs and plain paths load from disk, anything else has no artwork.
    static func resolve(_ raw: String?) -> ArtworkSource? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: trimmed) else { return nil }
            return .remote(url)
        }
        if lower.hasPrefix("file://") {
            guard let url = URL(string: trimmed), url.isFileURL else { return nil }
            return .local(url)
        }
        if trimmed.hasPrefix("/") {
            return .local(URL(fileURLWithPath: trimmed))
        }
        return nil
    }
}

// MARK: - Cache

/// Decodes cover bytes off the main actor and keeps decoded images in an
/// NSCache, so scrolling the library does not decode the same cover twice.
@MainActor
enum ArtworkCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func cached(_ key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    static func store(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }

    /// Reads the bytes for a source. Returns nil when the file is missing, the
    /// request fails, or the server answers with an error status.
    nonisolated static func fetchData(for source: ArtworkSource) async -> Data? {
        switch source {
        case .local(let url):
            return await Task.detached(priority: .utility) { () -> Data? in
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return try? Data(contentsOf: url)
            }.value
        case .remote(let url):
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.cachePolicy = .returnCacheDataElseLoad
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return nil
                }
                return data
            } catch {
                return nil
            }
        }
    }
}

// MARK: - Empty cover

/// The Lithic fallback cover: a `field` plane with a quiet 45 degree hatch
/// and a centred note in `fg3`, clipped to the artwork's cut by its holder.
struct EmptyCoverArt: View {
    @Environment(\.lithicTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                theme.colors.field
                HatchPattern(
                    spacing: 6,
                    lineWidth: 1,
                    color: theme.colors.fg.opacity(theme.colors.isDark ? 0.10 : 0.08)
                )
                Image(systemName: "music.note")
                    .font(.system(size: max(10, side * 0.34), weight: .regular))
                    .foregroundStyle(theme.colors.fg3)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

// MARK: - ArtworkView

/// A cover in a Lithic cut. Give it a `side` for thumbnails (40, 44, 56); leave
/// `side` nil to fill the proposed width as a square. A `file://` thumbnail is
/// read from disk, an http(s) one over the network, and anything missing
/// shows the Lithic empty cover instead of a hole.
struct ArtworkView: View {
    let thumbnailURL: String?
    var side: CGFloat?
    var cut: CGFloat

    @Environment(\.lithicTheme) private var theme
    @State private var image: UIImage?
    @State private var loadedKey: String?

    init(thumbnailURL: String?, side: CGFloat? = nil, cut: CGFloat = LithicCut.mid) {
        self.thumbnailURL = thumbnailURL
        self.side = side
        self.cut = cut
    }

    private var source: ArtworkSource? {
        ArtworkSource.resolve(thumbnailURL)
    }

    var body: some View {
        content
            .modifier(ArtworkSizing(side: side))
            .clipShape(CutRect(cut: cut))
            .overlay {
                CutRect(cut: cut)
                    .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
            }
            .task(id: source?.cacheKey ?? "none") {
                await load()
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                EmptyCoverArt()
            }
        }
    }

    @MainActor
    private func load() async {
        guard let source else {
            image = nil
            loadedKey = nil
            return
        }
        let key = source.cacheKey
        if loadedKey == key { return }
        loadedKey = key
        if let cached = ArtworkCache.cached(key) {
            image = cached
            return
        }
        image = nil
        let data = await ArtworkCache.fetchData(for: source)
        guard !Task.isCancelled, loadedKey == key else { return }
        if let data, let decoded = UIImage(data: data) {
            ArtworkCache.store(decoded, for: key)
            image = decoded
        } else {
            image = nil
        }
    }
}

/// Fixed square for thumbnails; a square that fits the proposed width for
/// full-width covers.
private struct ArtworkSizing: ViewModifier {
    let side: CGFloat?

    func body(content: Content) -> some View {
        if let side {
            content.frame(width: side, height: side)
        } else {
            content.aspectRatio(1, contentMode: .fit)
        }
    }
}

// MARK: - Artwork backdrop

/// The cover, heavily blurred, behind the Now Playing view (look/backdrop.go):
/// its tones are pressed toward the paper and it fades into `ground` at its
/// foot so the type below keeps the contrast it has on bare paper. It is
/// content, not chrome, and never moves.
struct ArtworkBackdrop: View {
    let thumbnailURL: String?

    @Environment(\.lithicTheme) private var theme
    @State private var image: UIImage?
    @State private var loadedKey: String?

    private var source: ArtworkSource? {
        ArtworkSource.resolve(thumbnailURL)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .blur(radius: 46, opaque: true)
                        .saturation(0.95)
                        .opacity(theme.colors.isDark ? 0.58 : 0.38)
                }
                LinearGradient(
                    stops: [
                        Gradient.Stop(color: theme.colors.ground.opacity(0.10), location: 0.0),
                        Gradient.Stop(color: theme.colors.ground.opacity(0.55), location: 0.60),
                        Gradient.Stop(color: theme.colors.ground, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .task(id: source?.cacheKey ?? "none") {
            await load()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @MainActor
    private func load() async {
        guard let source else {
            image = nil
            loadedKey = nil
            return
        }
        let key = source.cacheKey
        if loadedKey == key { return }
        loadedKey = key
        if let cached = ArtworkCache.cached(key) {
            image = cached
            return
        }
        image = nil
        let data = await ArtworkCache.fetchData(for: source)
        guard !Task.isCancelled, loadedKey == key else { return }
        if let data, let decoded = UIImage(data: data) {
            ArtworkCache.store(decoded, for: key)
            image = decoded
        } else {
            image = nil
        }
    }
}
