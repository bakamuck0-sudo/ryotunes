import SwiftUI

/// The Search place for pass 1. Search lands with the providers pass; until
/// then the field is shown disabled and the page says so plainly.
struct SearchView: View {
    let onOpenLibrary: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Search",
                    lead: "One field for every song, artist and station. It arrives with the providers pass."
                )
                .lithicReveal(0)

                LithicSearchField(
                    text: .constant(""),
                    prompt: "Songs, artists and stations",
                    isEnabled: false
                )
                .padding(.top, LithicMetrics.headerBottom)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Search"))
                .accessibilityValue(Text("Not available yet. Arrives with the providers pass."))
                .lithicReveal(1)

                EmptyState(
                    systemImage: "magnifyingglass",
                    title: "Nothing to search yet",
                    message: "When streaming providers arrive, this field finds songs across all of them. For now, your library lists every song on this iPhone."
                ) {
                    LithicPlaqueButton(
                        title: "Open library",
                        systemImage: "music.note.list",
                        tier: .quiet,
                        size: .regular,
                        action: onOpenLibrary
                    )
                }
                .padding(.top, LithicSpace.s5)
                .lithicReveal(2)

                LithicColophon(pageID: "search")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
    }
}
