import SwiftUI
import Foundation

// MARK: - Browse copy

/// Names and short lines shared by the browse surfaces (Home shelves, detail
/// pages, the Search source switch and the SoundCloud account row). Kept in
/// one place so a provider is called the same thing everywhere.
enum BrowseCopy {
    /// The catalogue providers Home and Search offer, in display order.
    static let catalogProviders: [ProviderID] = [.soundcloud, .youtube]

    /// The providers whose account libraries the Library place shows, in
    /// display order. Each provider's `library()` is read only while its own
    /// account is signed in (pass 5 adds YouTube Music).
    static let libraryProviders: [ProviderID] = [.soundcloud, .tidal, .youtube]

    static func providerName(_ id: ProviderID) -> String {
        switch id {
        case .soundcloud: return "SoundCloud"
        case .youtube: return "YouTube Music"
        case .tidal: return "TIDAL"
        case .spotify: return "Spotify"
        case .local: return "Local files"
        case .radio: return "Radio"
        }
    }

    static func kindTitle(_ kind: BrowseItemKind) -> String {
        switch kind {
        case .song: return "Song"
        case .album: return "Album"
        case .playlist: return "Playlist"
        case .artist: return "Artist"
        case .station: return "Station"
        }
    }

    /// What to say when a provider's call fails: the provider layer's short
    /// message when it has one, otherwise an honest connection line.
    static func errorMessage(for error: Error, provider: ProviderID) -> String {
        if let providerError = error as? ProviderError {
            return providerError.userMessage
        }
        return "Could not reach \(providerName(provider)). Check your connection and try again."
    }

    /// The invitation under the Search field when no query has been typed.
    static func searchIdleMessage(_ id: ProviderID) -> String {
        switch id {
        case .youtube: return "Type a song, artist or album to begin."
        default: return "Type a song, artist or mix to begin."
        }
    }
}

/// Section marks in the sheet's numbering: a 1-based index over the page's
/// section count, zero-padded ("02 / 07").
enum LithicOrdinal {
    static func mark(_ index: Int, of total: Int) -> String {
        String(format: "%02d / %02d", max(index, 0), max(total, 0))
    }
}

// MARK: - Provider mark

/// The provider's brand kicker: an 8 pt brand square (`providerFill`) and the
/// provider's name in mono capitals set in its readable brand ink
/// (`providerInk`), so SoundCloud and YouTube Music read as distinct groups
/// without spending the `sel` accent.
struct LithicProviderMark: View {
    let provider: ProviderID
    var showsName: Bool = true

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            CutRect(cut: LithicCut.token)
                .fill(theme.colors.providerFill(provider))
                .frame(width: 8, height: 8)
            if showsName {
                LithicText(
                    BrowseCopy.providerName(provider),
                    role: .monoSm,
                    color: theme.colors.providerInk(provider),
                    tracking: 1.2,
                    uppercase: true,
                    lineLimit: 1
                )
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Browse card

/// One browse item on a shelf: a cut-8 cover with a small kind tag on its
/// lower corner, the title over the subtitle. The kind tag ("Song", "Album",
/// "Playlist", "Artist") says what a tap will do before it is made: songs
/// play, the rest open their own page. While a song is being resolved the
/// cover wears a working seal in place of the tag.
struct LithicBrowseCard: View {
    let item: BrowseItem
    var isBusy: Bool = false
    /// When true the card stretches to the width it is offered (the Search
    /// card grid); shelves keep the fixed 132 pt measure (180 at accessibility
    /// sizes).
    var fillsWidth: Bool = false

    @Environment(\.lithicTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var cardWidth: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 180 : 132
    }

    private var trimmedSubtitle: String? {
        guard let subtitle = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty else {
            return nil
        }
        return subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            LithicText(item.title, role: .row, color: theme.colors.fg, lineLimit: 2)
                .padding(.top, 8)
            if let trimmedSubtitle {
                LithicText(trimmedSubtitle, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                    .padding(.top, 2)
            }
        }
        .frame(width: fillsWidth ? nil : cardWidth, alignment: .leading)
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityHint(Text(accessibilityHint))
    }

    private var cover: some View {
        artworkSquare
            .overlay(alignment: .bottomLeading) {
                if !isBusy {
                    kindTag.padding(6)
                }
            }
    }

    @ViewBuilder
    private var artworkSquare: some View {
        let art = ZStack {
            ArtworkView(
                thumbnailURL: item.thumbnailURL?.absoluteString,
                side: fillsWidth ? nil : cardWidth,
                cut: LithicCut.mid
            )
            if isBusy {
                CutRect(cut: LithicCut.mid)
                    .fill(theme.colors.ground.opacity(0.78))
                WorkingSeal(size: 22, color: theme.colors.sel)
            }
        }
        if fillsWidth {
            art.aspectRatio(1, contentMode: .fit)
        } else {
            art.frame(width: cardWidth, height: cardWidth)
        }
    }

    private var kindTag: some View {
        LithicText(
            BrowseCopy.kindTitle(item.kind),
            role: .monoSm,
            color: theme.colors.fg2,
            tracking: 1.0,
            uppercase: true,
            lineLimit: 1
        )
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background {
            CutRect(cut: LithicCut.tooltip)
                .fill(theme.colors.ground)
        }
        .overlay {
            CutRect(cut: LithicCut.tooltip)
                .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
        }
    }

    private var accessibilityLabel: String {
        var parts: [String] = [item.title, BrowseCopy.kindTitle(item.kind)]
        if let trimmedSubtitle { parts.append(trimmedSubtitle) }
        return parts.joined(separator: ", ")
    }

    private var accessibilityHint: String {
        switch item.kind {
        case .song: return "Plays this song now"
        case .album: return "Opens the album"
        case .playlist: return "Opens the playlist"
        case .artist: return "Opens the artist"
        case .station: return "Opens the station"
        }
    }
}

/// The press state of a shelf card: a press wash cut 8 over the card and a
/// 1 pt sink, nothing else moves.
struct LithicBrowseCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LithicBrowseCardButtonBody(configuration: configuration)
    }
}

private struct LithicBrowseCardButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    CutRect(cut: LithicCut.mid)
                        .fill(theme.colors.pressWash)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .offset(y: configuration.isPressed && !reduceMotion ? LithicMetrics.pressSink : 0)
            .animation(reduceMotion ? nil : LithicMotion.pressAnimation, value: configuration.isPressed)
    }
}

// MARK: - Shelf

/// A shelf on a page: a ruled section head with its ordinal, then a
/// horizontal run of `LithicBrowseCard`s that bleeds to the screen edges, so
/// cards scroll off the trailing side while the first card lines up with the
/// page inset.
struct LithicBrowseShelf: View {
    let title: String
    let mark: String
    let items: [BrowseItem]
    var busyItemID: String? = nil
    let onSelect: (BrowseItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: title, mark: mark)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: LithicMetrics.sectionTitleGap) {
                    ForEach(items) { item in
                        Button {
                            onSelect(item)
                        } label: {
                            LithicBrowseCard(item: item, isBusy: busyItemID == item.id)
                        }
                        .buttonStyle(LithicBrowseCardButtonStyle())
                    }
                }
                .padding(.horizontal, LithicMetrics.pageInset)
                .padding(.vertical, 4)
            }
            .padding(.horizontal, -LithicMetrics.pageInset)
            .padding(.top, 9)
        }
    }
}
