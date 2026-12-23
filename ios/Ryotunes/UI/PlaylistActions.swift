import SwiftUI
import Foundation

/// Error wording shared by the provider write actions (playlist edits, album
/// saves, radio starts, queue saves). Provider errors keep their short UI
/// message; store and playlist errors carry their own localized copy; anything
/// else falls back to the provider's connection line.
enum ProviderActionCopy {
    static func message(for error: Error, provider: ProviderID) -> String {
        if let providerError = error as? ProviderError {
            return providerError.userMessage
        }
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        return BrowseCopy.errorMessage(for: error, provider: provider)
    }
}

/// "Start radio" for YouTube Music tracks, shared by the Now Playing action
/// row and the track row context menu.
enum TrackRadioAction {
    static func canStart(_ track: Track, provider: (any MusicProvider)?) -> Bool {
        guard track.source == .youtube else { return false }
        return (provider as? any RadioStarter) != nil
    }

    @MainActor
    static func fetch(_ track: Track, env: AppEnvironment) async throws -> [Track] {
        guard let provider = env.providers.provider(forTrack: track),
              let starter = provider as? any RadioStarter else {
            throw ProviderError.unsupported
        }
        return try await starter.startRadio(trackID: track.id)
    }

    /// Runs the radio start from a context menu: starts a new queue from the
    /// returned tracks, raises "Radio started" or explains the failure.
    @MainActor
    static func startFromMenu(_ track: Track, env: AppEnvironment, overlays: LithicOverlayCenter) {
        guard canStart(track, provider: env.providers.provider(forTrack: track)) else { return }
        let playback = env.playback
        let title = track.title
        Task { @MainActor in
            do {
                let tracks = try await fetch(track, env: env)
                guard !Task.isCancelled else { return }
                guard !tracks.isEmpty else {
                    overlays.present(LithicDialogModel(
                        title: "Could not start radio",
                        message: "YouTube Music did not return any tracks for “\(title)”.",
                        actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                    ))
                    return
                }
                playback.play(tracks: tracks, startingAt: 0)
                LithicHaptics.tap()
                overlays.showPlacard("Radio started")
            } catch {
                if error is CancellationError { return }
                overlays.present(LithicDialogModel(
                    title: "Could not start radio",
                    message: ProviderActionCopy.message(for: error, provider: .youtube),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }
}
