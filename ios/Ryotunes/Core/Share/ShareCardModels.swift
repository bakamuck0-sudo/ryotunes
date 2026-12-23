import CoreGraphics
import Foundation

/// Visual look of a share card (Go `look.CardStyle`).
enum ShareCardStyle: String, CaseIterable, Identifiable, Sendable {
    case holo
    case lyrics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .holo: return "Holo card"
        case .lyrics: return "Lyrics"
        }
    }
}

/// Poster shape a share card is drawn in (Go `look.CardFormat`).
enum ShareCardFormat: String, CaseIterable, Identifiable, Sendable {
    case story
    case post
    case square
    case wide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .story: return "Story"
        case .post: return "Post"
        case .square: return "Square"
        case .wide: return "Wide"
        }
    }

    var hint: String {
        switch self {
        case .story: return "Reels, TikTok, Shorts, Stories"
        case .post: return "X, Instagram, Threads, Bluesky"
        case .square: return "Discord, Telegram, WhatsApp"
        case .wide: return "X, Mastodon, YouTube posts"
        }
    }

    /// Exact pixel size of the rendered PNG.
    var pixelSize: CGSize {
        switch self {
        case .story: return CGSize(width: 1080, height: 1920)
        case .post: return CGSize(width: 1080, height: 1350)
        case .square: return CGSize(width: 1080, height: 1080)
        case .wide: return CGSize(width: 1600, height: 900)
        }
    }

    /// Insets (left, top, right, bottom) that keep content clear of the
    /// social app's own chrome.
    var safeInsets: (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat) {
        switch self {
        case .story: return (left: 120, top: 160, right: 120, bottom: 200)
        case .post: return (left: 100, top: 84, right: 100, bottom: 84)
        case .square: return (left: 96, top: 80, right: 96, bottom: 80)
        case .wide: return (left: 110, top: 96, right: 110, bottom: 96)
        }
    }
}

/// Collectible rarity earned by plays in the last 30 days
/// (Go `look.CardRarity`).
enum ShareCardRarity: String, CaseIterable, Sendable {
    case common
    case rare
    case epic
    case legendary
    case mythic

    var title: String {
        switch self {
        case .common: return "Common"
        case .rare: return "Rare"
        case .epic: return "Epic"
        case .legendary: return "Legendary"
        case .mythic: return "Mythic"
        }
    }

    /// Plays in 30 days needed to earn each rarity, lowest first.
    private static let thresholds: [ShareCardRarity: Int] = [
        .common: 0,
        .rare: 3,
        .epic: 6,
        .legendary: 12,
        .mythic: 25,
    ]

    /// Rarity earned by `plays` in the last 30 days.
    static func forPlays(_ plays: Int) -> ShareCardRarity {
        var earned: ShareCardRarity = .common
        for rarity in [ShareCardRarity.rare, .epic, .legendary, .mythic] {
            if let threshold = thresholds[rarity], plays >= threshold {
                earned = rarity
            }
        }
        return earned
    }
}

/// Everything a share card draws, resolved from a track and a moment.
struct ShareCardModel: Equatable, Sendable {
    let title: String
    let artists: String
    let album: String?
    let duration: Double
    let position: Double
    let style: ShareCardStyle
    let format: ShareCardFormat
    let serial: Int
    let rarity: ShareCardRarity
    let lyricLine: String?
    let lyricNextLine: String?
    let artworkURL: URL?
    let brandName: String
    let site: String
}
