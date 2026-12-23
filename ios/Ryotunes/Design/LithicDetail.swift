import SwiftUI
import Foundation

// MARK: - Detail bar

/// The small head over a pushed detail page: a 44 pt back chevron, the sheet's
/// running line ("Ryotunes / Playlist"), and the provider's brand mark at the
/// far edge (omitted when the page belongs to no single provider, as on the
/// Recap). The system navigation bar is hidden on these pages; this bar is
/// their only chrome, so the masthead and bottom navigation stay untouched.
struct LithicDetailBar: View {
    let section: String
    let provider: ProviderID?
    let onBack: () -> Void

    @Environment(\.lithicTheme) private var theme

    /// `provider` is optional so a page that belongs to no single source (the
    /// Recap) can wear the same bar without a provider mark.
    init(section: String, provider: ProviderID? = nil, onBack: @escaping () -> Void) {
        self.section = section
        self.provider = provider
        self.onBack = onBack
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 17))
            .accessibilityLabel(Text("Back"))

            LithicText(
                "Ryotunes / \(section)",
                role: .monoSm,
                color: theme.colors.fg2,
                tracking: 1.4,
                uppercase: true,
                lineLimit: 1
            )
            .minimumScaleFactor(0.8)
            .layoutPriority(1)

            Spacer(minLength: 4)

            if let provider {
                LithicProviderMark(provider: provider)
            }
        }
        .frame(minHeight: 44)
    }
}

// MARK: - Detail head

/// The head of a playlist, album or artist page: the cut-8 cover beside the
/// kicker ("Playlist", "Album", "Artist"), the title in `hero` and an optional
/// subtitle, then the spec strip (monoSm labels in `fg3`, values in `fg`, 18
/// apart) like a page head. At accessibility sizes the cover sits above the
/// words so the title keeps the full width.
struct LithicDetailHead: View {
    let thumbnailURL: URL?
    let kicker: String
    let title: String
    var subtitle: String? = nil
    var facts: [SpecFact] = []

    @Environment(\.lithicTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var artworkSide: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 160 : 132
    }

    private var trimmedSubtitle: String? {
        guard let subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty else {
            return nil
        }
        return subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    artwork
                    words
                }
            } else {
                HStack(alignment: .top, spacing: LithicMetrics.sectionTitleGap) {
                    artwork
                    words
                }
            }
            if !facts.isEmpty {
                factsStrip
                    .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artwork: some View {
        ArtworkView(thumbnailURL: thumbnailURL?.absoluteString, side: artworkSide, cut: LithicCut.mid)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicText(kicker, role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
            LithicText(title, role: .hero, color: theme.colors.fg, lineLimit: 3)
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
            if let trimmedSubtitle {
                LithicText(trimmedSubtitle, role: .detail, color: theme.colors.fg2, lineLimit: 2)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var factsStrip: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            ForEach(Array(facts.enumerated()), id: \.offset) { pair in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    LithicText(
                        pair.element.label,
                        role: .monoSm,
                        color: theme.colors.fg3,
                        tracking: 1.2,
                        uppercase: true,
                        lineLimit: 1
                    )
                    LithicText(
                        pair.element.value,
                        role: .monoSm,
                        color: pair.element.lit ? theme.colors.sel : theme.colors.fg,
                        tracking: 1.2,
                        lineLimit: 1
                    )
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Loading slab

/// A waiting block for a page or provider that is still on its way: a lapis
/// working seal beside the title, with a detail line under it.
struct LithicLoadSlab: View {
    let title: String
    let detail: String

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    WorkingSeal(size: 16, color: theme.colors.lapis)
                    LithicText(title, role: .row, color: theme.colors.fg, lineLimit: 1)
                    Spacer(minLength: 0)
                }
                LithicText(detail, role: .detail, color: theme.colors.fg2, lineLimit: 2)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title). \(detail)"))
    }
}

// MARK: - Error slab

/// A failure block: the jasper alert glyph beside the title, the message under
/// it, and a line "Try again" plaque when the caller can retry.
struct LithicErrorSlab: View {
    let title: String
    let message: String
    var retryTitle: String = "Try again"
    var onRetry: (() -> Void)? = nil

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.colors.jasper)
                        .accessibilityHidden(true)
                    LithicText(title, role: .row, color: theme.colors.fg, lineLimit: 2)
                }
                LithicText(message, role: .detail, color: theme.colors.fg2)
                    .padding(.top, 4)
                    .fixedSize(horizontal: false, vertical: true)
                if let onRetry {
                    HStack(spacing: 8) {
                        LithicPlaqueButton(
                            title: retryTitle,
                            systemImage: "arrow.clockwise",
                            tier: .line,
                            size: .small,
                            action: onRetry
                        )
                        Spacer(minLength: 0)
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
