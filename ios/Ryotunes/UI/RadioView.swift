import SwiftUI

/// The Radio place for pass 1. Stations arrive with the providers pass, so
/// the page says exactly that and points to the music that does play today.
struct RadioView: View {
    let onOpenLibrary: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Radio",
                    lead: "Stations from SoundCloud and TIDAL, when the providers arrive."
                )
                .lithicReveal(0)

                EmptyState(
                    systemImage: "dot.radiowaves.left.and.right",
                    title: "No stations yet",
                    message: "Radio arrives with the providers pass. Until then, the music you imported plays from the library."
                ) {
                    LithicPlaqueButton(
                        title: "Open library",
                        systemImage: "music.note.list",
                        tier: .quiet,
                        size: .regular,
                        action: onOpenLibrary
                    )
                }
                .padding(.top, LithicMetrics.headerBottom)
                .lithicReveal(1)

                LithicColophon(pageID: "radio")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
    }
}
