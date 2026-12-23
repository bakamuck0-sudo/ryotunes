import Foundation
import Network
import Observation

/// One computer advertising `_ryotunes._tcp` on the local network.
struct RemoteComputer: Identifiable {
    let id: String
    let name: String
    let endpoint: NWEndpoint

    init(id: String, name: String, endpoint: NWEndpoint) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
    }
}

extension RemoteComputer: Equatable, Hashable {
    static func == (lhs: RemoteComputer, rhs: RemoteComputer) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Bonjour discovery state surfaced to the UI.
enum RemoteDiscoveryState: Equatable, Sendable {
    case idle
    case searching
    case ready
    case failed(String)
    case denied
}

/// Browses for `_ryotunes._tcp` services advertised by Ryotunes on the LAN.
@MainActor
@Observable
final class RemoteDiscovery {
    private(set) var computers: [RemoteComputer] = []
    private(set) var state: RemoteDiscoveryState = .idle

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let queue = DispatchQueue(label: "dev.ryoku.ryotunes.remote.discovery")

    init() {}

    /// Starts (or restarts) Bonjour browsing. Safe to call repeatedly.
    func start() {
        stop()
        generation += 1
        let currentGeneration = generation
        state = .searching
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_ryotunes._tcp", domain: nil)
        let parameters = NWParameters.tcp
        let browser = NWBrowser(for: descriptor, using: parameters)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.state = Self.state(for: newState)
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.computers = Self.computers(from: results)
            }
        }
        browser.start(queue: queue)
    }

    /// Cancels browsing and clears discovered computers.
    func stop() {
        generation += 1
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        state = .idle
        computers = []
    }

    // MARK: - Pure mapping helpers (unit-tested)

    static func state(for browserState: NWBrowser.State) -> RemoteDiscoveryState {
        switch browserState {
        case .setup:
            return .searching
        case .ready:
            return .ready
        case .waiting(let error):
            return isPermissionDenied(error) ? .denied : .searching
        case .failed(let error):
            if isPermissionDenied(error) { return .denied }
            let message = error.localizedDescription
            return .failed(message.isEmpty ? "Local network discovery failed." : message)
        case .cancelled:
            return .idle
        default:
            return .idle
        }
    }

    static func isPermissionDenied(_ error: NWError) -> Bool {
        switch error {
        case .posix(let code):
            return code == .EACCES || code == .EPERM
        case .dns:
            let text = String(describing: error).lowercased()
            return text.contains("denied") || text.contains("policy") || text.contains("permitted")
        default:
            return false
        }
    }

    static func computers(from results: Set<NWBrowser.Result>) -> [RemoteComputer] {
        var seen = Set<String>()
        var out: [RemoteComputer] = []
        for result in results {
            let computer = makeComputer(endpoint: result.endpoint)
            if seen.insert(computer.id).inserted {
                out.append(computer)
            }
        }
        return out.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order == .orderedSame { return lhs.id < rhs.id }
            return order == .orderedAscending
        }
    }

    static func makeComputer(endpoint: NWEndpoint) -> RemoteComputer {
        let rawName = serviceName(from: endpoint) ?? String(describing: endpoint)
        return RemoteComputer(
            id: endpointID(endpoint),
            name: displayName(serviceName: rawName),
            endpoint: endpoint
        )
    }

    /// Raw Bonjour service instance name, e.g. `Ryotunes on studio`.
    static func serviceName(from endpoint: NWEndpoint) -> String? {
        if case let .service(name, _, _, _) = endpoint {
            return name
        }
        return nil
    }

    /// Turns the advertised service instance name into the computer name.
    static func displayName(serviceName: String) -> String {
        let prefix = "Ryotunes on "
        if serviceName.hasPrefix(prefix) {
            let trimmed = String(serviceName.dropFirst(prefix.count))
            return trimmed.isEmpty ? serviceName : trimmed
        }
        return serviceName
    }

    static func endpointID(_ endpoint: NWEndpoint) -> String {
        if case let .service(name, type, domain, _) = endpoint {
            return "\(name)|\(type)|\(domain)"
        }
        return String(describing: endpoint)
    }

    /// Extracts a host and port from a `.hostPort` endpoint (manual pairing
    /// and tests); `.service` endpoints return nil.
    static func hostPort(from endpoint: NWEndpoint) -> (host: String, port: Int)? {
        if case let .hostPort(host, port) = endpoint {
            return (hostString(host), Int(port.rawValue))
        }
        return nil
    }

    static func hostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address):
            return "\(address)"
        case .ipv6(let address):
            return "\(address)"
        case .name(let name, _):
            return name
        default:
            return "\(host)"
        }
    }
}
