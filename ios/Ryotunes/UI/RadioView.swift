import SwiftUI

/// The Radio place: stations are not served yet, so the page says exactly that
/// and points to the music that does play today.
struct RadioView: View {
    let onOpenLibrary: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Radio",
                    lead: "Stations, when they arrive."
                )
                .lithicReveal(0)

                EmptyState(
                    systemImage: "dot.radiowaves.left.and.right",
                    title: "No stations yet",
                    message: "Stations are not available yet. Until then, the shelves on Home and the music you imported play as usual."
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
