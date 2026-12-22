import SwiftUI

// MARK: - Paper background

/// The Lithic paper behind a page that lives inside a `NavigationStack`: the
/// ground plus the registration sheet, drawn so the sheet's grid continues the
/// grid RootView shows behind the masthead and at the foot of the shell.
///
/// iOS 17's `NavigationStack` container paints an opaque system background
/// over RootView's `RegistrationSheet`, so every page inside the stack
/// (`HomeView`'s root, `PlaylistDetailView`, `ArtistDetailView`) puts this
/// behind its transparent `ScrollView`. The sheet is laid out in window
/// coordinates: its canvas starts at the window's top-leading corner and is
/// clipped to the page, so dots, plus marks and register crosses line up with
/// RootView's sheet instead of restarting at the content's own top edge (which
/// would leave a visible seam under the masthead). Because the canvas is
/// anchored to the window rather than the page, the paper also stays put
/// during the push and place-switch slide while the page's content travels
/// over it.
struct LithicPaperBackground: View {
    @Environment(\.lithicTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            // The canvas must reach the window's top-leading corner after the
            // offset, and at least as far as the page's trailing and bottom
            // edges (which sit at origin + size in window coordinates).
            let sheetWidth = max(proxy.size.width + frame.minX, 0)
            let sheetHeight = max(proxy.size.height + frame.minY, 0)
            theme.colors.ground
                .overlay(alignment: .topLeading) {
                    RegistrationSheet()
                        .frame(width: sheetWidth, height: sheetHeight, alignment: .topLeading)
                        .offset(x: -frame.minX, y: -frame.minY)
                }
                .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Puts the Lithic ground and registration sheet behind this page, aligned
    /// with RootView's sheet. Apply it to the page content (the `ScrollView`)
    /// of every page inside a `NavigationStack`, where the stack's container
    /// otherwise covers the shell's paper with a system background. The
    /// content itself stays transparent, so the sheet shows through while it
    /// scrolls.
    func lithicPaperBackground() -> some View {
        background(LithicPaperBackground())
    }
}
