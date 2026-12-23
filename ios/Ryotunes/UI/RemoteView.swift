import SwiftUI
import Foundation

/// The Computer place (03 接続): control Ryotunes running on a computer over
/// the local network. Audio stays on the computer; this iPhone mirrors its
/// now playing state, queue and browse shelves, and sends play, queue,
/// transport and search commands.
///
/// While unpaired it shows `RemoteUnpairedView` (nearby computers found by
/// Bonjour, the manual address and code form, saved pairing, connecting,
/// failed and unauthorized states). Once connected it shows
/// `RemoteDashboardView` with the computer's name, Now Playing, Up next,
/// Search and Home shelves. Playlist, album and artist cards push remote
/// detail pages inside the place's own `NavigationStack`; disconnecting or
/// losing the connection pops them and returns to the pairing states.
struct RemoteView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var path: [RemoteRoute] = []
    @State private var didPrepare = false

    var body: some View {
        NavigationStack(path: $path) {
            rootContent
                .lithicPaperBackground()
                .navigationDestination(for: RemoteRoute.self) { route in
                    RemoteRouteDestination(route: route, onOpen: { next in
                        path.append(next)
                    })
                    .toolbar(.hidden, for: .navigationBar)
                }
                .toolbar(.hidden, for: .navigationBar)
        }
        .task {
            await prepareIfNeeded()
        }
        .onChange(of: env.remote.isConnected) { _, connected in
            if !connected, !path.isEmpty {
                path.removeAll()
            }
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        if env.remote.connectionState == .connected {
            RemoteDashboardView(onOpen: { route in
                path.append(route)
            })
        } else {
            RemoteUnpairedView()
        }
    }

    /// First appearance of the place: reconnect to a saved computer, or start
    /// looking for nearby computers when there is none.
    @MainActor
    private func prepareIfNeeded() async {
        guard !didPrepare else { return }
        didPrepare = true
        let remote = env.remote
        switch remote.connectionState {
        case .idle:
            if remote.hasSavedPairing {
                await remote.connectSaved()
            } else {
                remote.startDiscovery()
            }
        case .discovering:
            if !remote.isDiscovering {
                remote.startDiscovery()
            }
        default:
            break
        }
    }
}
