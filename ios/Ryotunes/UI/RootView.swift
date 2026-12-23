import SwiftUI
import Foundation

// MARK: - Places

/// The six places of the iPhone shell, numbered as on the desktop sheet
/// (docs/DESIGN.md "Numbering and glosses"): Home 00, Library 01, Radio 02,
/// Computer 03, Settings 05, Search 06. The gloss is the real Japanese word
/// for the place.
enum LithicPlace: String, CaseIterable, Identifiable {
    case home
    case search
    case library
    case radio
    case remote
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .library: return "Library"
        case .radio: return "Radio"
        case .remote: return "Computer"
        case .settings: return "Settings"
        }
    }

    var ordinal: String {
        switch self {
        case .home: return "00"
        case .library: return "01"
        case .radio: return "02"
        case .remote: return "03"
        case .settings: return "05"
        case .search: return "06"
        }
    }

    var gloss: String {
        switch self {
        case .home: return "表紙"
        case .library: return "書庫"
        case .radio: return "放送"
        case .remote: return "接続"
        case .settings: return "設定"
        case .search: return "検索"
        }
    }

    /// Where the reader is, in the masthead's spaced capitals.
    var mastheadPlace: String {
        switch self {
        case .home: return "Home"
        default: return "Ryotunes / \(title)"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .library: return "music.note.list"
        case .radio: return "dot.radiowaves.left.and.right"
        case .remote: return "desktopcomputer"
        case .settings: return "gearshape"
        }
    }

    /// The current place wears its filled glyph (docs/DESIGN.md "Type and icons").
    var filledSymbol: String {
        switch self {
        case .home: return "house.fill"
        case .search: return "magnifyingglass"
        case .library: return "music.note.list"
        case .radio: return "dot.radiowaves.left.and.right"
        case .remote: return "desktopcomputer"
        case .settings: return "gearshape.fill"
        }
    }

    var index: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    /// The ruler marker's place among the six: 0 for Home, 1 for the last place.
    var markerProgress: CGFloat {
        let last = max(Self.allCases.count - 1, 1)
        return CGFloat(index) / CGFloat(last)
    }

    /// "P 02/06": the place's position among the six, as the masthead gives a
    /// page's place among all pages.
    var position: String {
        String(format: "P %02d/%02d", index + 1, Self.allCases.count)
    }
}

// MARK: - Root

/// The full-screen Lithic shell for iPhone: the registration sheet and ground
/// paper, the masthead with its tick ruler, the current place, and the docked
/// mini player and bottom navigation. Now Playing opens as a full-screen cover.
/// RootView also hosts the share-card cover (`env.shareCards.request`) above
/// every place, so any screen can present a poster of a track.
struct RootView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var place: LithicPlace = RootView.launchPlace()
    @State private var showNowPlaying = false
    @State private var overlays = LithicOverlayCenter()

    /// Screenshot / UI-automation hook: launching with `-uiPlace search`
    /// (and any other `LithicPlace` raw value) opens that place immediately.
    /// Normal launches still start on Home.
    private static func launchPlace() -> LithicPlace {
        let args = ProcessInfo.processInfo.arguments
        if let flag = args.firstIndex(of: "-uiPlace"), flag + 1 < args.count,
           let requested = LithicPlace(rawValue: args[flag + 1]) {
            return requested
        }
        return .home
    }

    private var theme: LithicTheme {
        LithicTheme.system(colorScheme)
    }

    var body: some View {
        @Bindable var shareCards = env.shareCards
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                MastheadBar(place: place)

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if let placard = overlays.placard {
                            LithicPlacardView(model: placard, onDismiss: { overlays.dismissPlacard() })
                                .id(placard.id)
                                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                                .padding(.bottom, LithicMetrics.placardBottom)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }

                bottomStack
            }
        }
        .background(theme.colors.ground)
        .overlay {
            if let dialog = overlays.dialog {
                LithicDialogView(model: dialog, onDismiss: { overlays.dismissDialog() })
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : LithicMotion.placardInAnimation, value: overlays.placard?.id)
        .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: overlays.dialog?.id)
        .environment(\.lithicTheme, theme)
        .environment(overlays)
        .fullScreenCover(isPresented: $showNowPlaying) {
            NowPlayingView()
                .environment(env)
                .environment(\.lithicTheme, theme)
        }
        .fullScreenCover(
            item: showNowPlaying ? Binding<ShareCardRequest?>.constant(nil) : $shareCards.request
        ) { request in
            ShareCardSheet(request: request)
                .environment(env)
                .environment(\.lithicTheme, theme)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        Group {
            switch place {
            case .home:
                HomeView(
                    onOpenNowPlaying: { showNowPlaying = true },
                    onOpenLibrary: { select(.library) }
                )
            case .search:
                SearchView(onOpenLibrary: { select(.library) })
            case .library:
                LibraryView()
            case .radio:
                RadioView(onOpenLibrary: { select(.library) })
            case .remote:
                RemoteView()
            case .settings:
                SettingsView()
            }
        }
        .id(place)
        .transition(
            reduceMotion
                ? AnyTransition.opacity
                : AnyTransition.asymmetric(
                    insertion: AnyTransition.opacity.combined(with: AnyTransition.offset(x: 14, y: 0)),
                    removal: AnyTransition.opacity
                )
        )
    }

    @ViewBuilder
    private var bottomStack: some View {
        VStack(spacing: 0) {
            if env.playback.current != nil {
                MiniPlayerBar(onOpen: { showNowPlaying = true })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            LithicBottomBar(selection: place, onSelect: { newPlace in select(newPlace) })
        }
        .background(theme.colors.ground)
        .animation(reduceMotion ? nil : LithicMotion.navigateAnimation, value: env.playback.current?.id)
    }

    // MARK: Actions

    @MainActor
    private func select(_ newPlace: LithicPlace) {
        guard newPlace != place else { return }
        LithicHaptics.select()
        if reduceMotion {
            place = newPlace
        } else {
            withAnimation(LithicMotion.selectAnimation) {
                place = newPlace
            }
        }
    }
}

// MARK: - Masthead

/// The masthead over the sheet (components/sheet/Masthead.qml): the page
/// number "§ 01" in `sel`, the place in spaced capitals `fg2`, its gloss in
/// `fg3`, and the position at the far edge, with the tick ruler 2 below.
/// The ruler's accent marker shows which of the six places is open.
struct MastheadBar: View {
    let place: LithicPlace

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("§ \(place.ordinal)", role: .monoSm, color: theme.colors.sel, tracking: 0.8, lineLimit: 1)
                LithicText(place.mastheadPlace, role: .monoSm, color: theme.colors.fg2, tracking: 1.4, uppercase: true, lineLimit: 1)
                LithicText(place.gloss, role: .caption, color: theme.colors.fg3, tracking: 1, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(place.position, role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .frame(height: LithicMetrics.mastheadHeight)

            TickRuler(progress: place.markerProgress)
                .padding(.horizontal, LithicMetrics.pageInset)
                .padding(.top, 2)
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Bottom navigation

/// The six places on the window's paper under a hairline (chrome/bottomnav.go):
/// the open place wears the travelling cut-8 selection wash and its filled
/// glyph in `sel`, with its label in `fg`; the others rest in `fg3`. Every
/// tile is 48 pt tall inside the 56 pt bar, well over the 44 pt target; the
/// six labels share the width equally and shrink to fit ("Computer" is the
/// widest) instead of wrapping or clipping on a 375 pt screen.
struct LithicBottomBar: View {
    let selection: LithicPlace
    let onSelect: (LithicPlace) -> Void

    @Environment(\.lithicTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var washNamespace

    var body: some View {
        VStack(spacing: 0) {
            LithicHairline(color: theme.colors.vein)
            HStack(spacing: 0) {
                ForEach(LithicPlace.allCases) { place in
                    Button {
                        onSelect(place)
                    } label: {
                        item(for: place)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(place.title))
                    .accessibilityAddTraits(place == selection ? AccessibilityTraits.isSelected : AccessibilityTraits())
                }
            }
            .padding(.horizontal, LithicMetrics.bottomItemInset)
            .padding(.vertical, LithicMetrics.bottomItemInset)
        }
        .background(theme.colors.ground)
    }

    @ViewBuilder
    private func item(for place: LithicPlace) -> some View {
        let selected = place == selection
        VStack(spacing: 3) {
            Image(systemName: selected ? place.filledSymbol : place.symbol)
                .font(.system(size: LithicMetrics.bottomGlyph, weight: selected ? .semibold : .regular))
                .frame(height: 22)
                .foregroundStyle(selected ? theme.colors.sel : theme.colors.fg3)
            Text(place.title)
                .font(LithicType.font(.monoSm, dynamicTypeSize: dynamicTypeSize))
                .textCase(.uppercase)
                .tracking(1.1)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .allowsTightening(true)
                .foregroundStyle(selected ? theme.colors.fg : theme.colors.fg3)
        }
        .frame(maxWidth: .infinity)
        .frame(height: LithicMetrics.bottomItemHeight)
        .background {
            if selected {
                CutRect(cut: LithicCut.small)
                    .fill(theme.colors.selectWash)
                    .matchedGeometryEffect(id: "lithic.bottomBar.wash", in: washNamespace)
            }
        }
        .contentShape(CutRect(cut: LithicCut.small))
    }
}
