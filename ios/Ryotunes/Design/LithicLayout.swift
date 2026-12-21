import SwiftUI

// MARK: - Page head

/// One counted fact in the spec strip under a page title: label in mono
/// capitals `fg3` tracking 1.2, then 6 pt later the value in mono `fg`, or
/// `sel` when lit (components/PageHeader.qml).
struct SpecFact {
    let label: String
    let value: String
    var lit: Bool

    init(label: String, value: String, lit: Bool = false) {
        self.label = label
        self.value = value
        self.lit = lit
    }
}

/// A page's head (components/PageHeader.qml, layout.md "The page head"):
/// title in `pageTitle`, a lead sentence in `body` `fg2` 4 below, an optional
/// action at the title line's end, and the spec strip 16 below.
struct LithicPageHead<Trailing: View>: View {
    let title: String
    let lead: String
    let facts: [SpecFact]
    let trailing: Trailing

    @Environment(\.lithicTheme) private var theme

    init(title: String, lead: String, facts: [SpecFact] = [], @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.lead = lead
        self.facts = facts
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 13) {
                LithicText(title, role: .pageTitle, color: theme.colors.fg, lineLimit: 2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing
            }
            LithicText(lead, role: .body, color: theme.colors.fg2)
                .padding(.top, 4)
            if !facts.isEmpty {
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
                .padding(.top, 16)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension LithicPageHead where Trailing == EmptyView {
    init(title: String, lead: String, facts: [SpecFact] = []) {
        self.init(title: title, lead: lead, facts: facts) { EmptyView() }
    }
}

// MARK: - Section head

/// A ruled section head (Lithic/Section.qml): the title in `section`, a 1 pt
/// vein hairline 13 after it to 13 before the mark, and the mark (an ordinal
/// such as "01 / 02" or a count) in `monoSm` `fg3` at the far edge.
struct LithicSectionHead: View {
    let title: String
    var mark: String?

    @Environment(\.lithicTheme) private var theme

    init(title: String, mark: String? = nil) {
        self.title = title
        self.mark = mark
    }

    var body: some View {
        HStack(alignment: .center, spacing: 13) {
            LithicText(title, role: .section, color: theme.colors.fg, lineLimit: 1)
                .layoutPriority(1)
            Rectangle()
                .fill(theme.colors.vein)
                .frame(height: LithicMetrics.hairline)
                .frame(maxWidth: .infinity)
            if let mark {
                LithicText(mark, role: .monoSm, color: theme.colors.fg3, tracking: 0.8, uppercase: true, lineLimit: 1)
            }
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Slab

/// A section's slab: the paper cut 8, set off by a 1 pt vein hairline, never
/// a lighter plate (Lithic/Slab.qml). Inset 21 by default; pass 0 when the
/// slab holds full-bleed rows that carry their own 13 pt padding.
struct LithicSlab<Content: View>: View {
    let inset: CGFloat
    let content: Content

    @Environment(\.lithicTheme) private var theme

    init(inset: CGFloat = LithicMetrics.slabInset, @ViewBuilder content: () -> Content) {
        self.inset = inset
        self.content = content()
    }

    var body: some View {
        content
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                CutRect(cut: LithicCut.mid)
                    .fill(theme.colors.slab)
            }
            .overlay {
                CutRect(cut: LithicCut.mid)
                    .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
            }
    }
}

// MARK: - Facts

/// One label and value line for `LithicFacts`.
struct LithicFact {
    let label: String
    let value: String

    init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// Label and value rows at least 44 tall with no line between (components.md,
/// Facts): labels in `fg3` in a 140 pt column, values 21 after in `fg`, both
/// wrapping. At accessibility sizes the column folds so both keep their room.
struct LithicFacts: View {
    let rows: [LithicFact]
    var labelWidth: CGFloat

    @Environment(\.lithicTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(rows: [LithicFact], labelWidth: CGFloat = LithicMetrics.factsLabelWidth) {
        self.rows = rows
        self.labelWidth = labelWidth
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { pair in
                HStack(alignment: .firstTextBaseline, spacing: LithicMetrics.factsColumnGap) {
                    LithicText(pair.element.label, role: .detail, color: theme.colors.fg3)
                        .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : labelWidth, alignment: .leading)
                    LithicText(pair.element.value, role: .detail, color: theme.colors.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 8)
                .frame(minHeight: LithicMetrics.factsRowHeight)
            }
        }
    }
}

// MARK: - Setting row

/// A setting row: title in `row` `fg`, detail in `detail` `fg2` 2 below, and
/// a short right-aligned control 21 after the text (components.md, Setting row).
struct LithicSettingRow<Trailing: View>: View {
    let title: String
    let detail: String?
    let trailing: Trailing

    @Environment(\.lithicTheme) private var theme

    init(title: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: LithicMetrics.factsColumnGap) {
            VStack(alignment: .leading, spacing: 2) {
                LithicText(title, role: .row, color: theme.colors.fg)
                if let detail {
                    LithicText(detail, role: .detail, color: theme.colors.fg2)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: LithicMetrics.factsRowHeight)
    }
}

extension LithicSettingRow where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

// MARK: - Empty state

/// Lithic's empty state (kit/empty.go): a 72 pt octagonal `vein` frame with a
/// 30 pt `fg3` glyph, 21 below it the title, 8 below that a body sentence up
/// to 420 wide, and the next actions 21 below, 8 apart.
struct EmptyState<Actions: View>: View {
    let systemImage: String
    let title: String
    let message: String
    let actions: Actions

    @Environment(\.lithicTheme) private var theme

    init(systemImage: String, title: String, message: String, @ViewBuilder actions: () -> Actions) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                CutRect(cut: LithicCut.emptyFrame)
                    .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
                Image(systemName: systemImage)
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(theme.colors.fg3)
            }
            .frame(width: LithicMetrics.emptyFrame, height: LithicMetrics.emptyFrame)
            .accessibilityHidden(true)

            LithicText(title, role: .section, color: theme.colors.fg, alignment: .center)
                .padding(.top, LithicMetrics.emptyFrameGap)
            LithicText(message, role: .body, color: theme.colors.fg2, alignment: .center)
                .frame(maxWidth: LithicMetrics.emptyBodyMax)
                .padding(.top, LithicMetrics.emptyTitleGap)
            actions
                .padding(.top, LithicMetrics.emptyFrameGap)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
    }
}

extension EmptyState where Actions == EmptyView {
    init(systemImage: String, title: String, message: String) {
        self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
    }
}

// MARK: - Colophon

/// The sheet's foot line (components/sheet/Colophon.qml): the motto's gloss
/// 力と美のために in `caption` tracking 2 `fg3`, and the page id at the far
/// edge in mono capitals.
struct LithicColophon: View {
    let pageID: String

    @Environment(\.lithicTheme) private var theme

    init(pageID: String) {
        self.pageID = pageID
    }

    var body: some View {
        VStack(spacing: 8) {
            LithicHairline(color: theme.colors.lineWash)
            HStack(alignment: .firstTextBaseline, spacing: 13) {
                LithicText("力と美のために", role: .caption, color: theme.colors.fg3, tracking: 2)
                Spacer(minLength: 8)
                LithicText("Ryotunes / \(pageID)", role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
