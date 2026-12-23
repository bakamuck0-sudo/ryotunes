import Foundation
import Observation

/// Request to present a share card for one track.
struct ShareCardRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let track: Track

    init(id: UUID = UUID(), track: Track) {
        self.id = id
        self.track = track
    }
}

/// Presents the share-card cover from any screen (pass 10).
@MainActor
@Observable
final class ShareCardPresenter {
    var request: ShareCardRequest?

    init() {}

    /// Opens the share card for `track`.
    func present(_ track: Track) {
        request = ShareCardRequest(track: track)
    }

    /// Closes the share card cover.
    func dismiss() {
        request = nil
    }
}
