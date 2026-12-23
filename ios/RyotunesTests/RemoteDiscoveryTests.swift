import Foundation
import Network
import XCTest
@testable import Ryotunes

@MainActor
final class RemoteDiscoveryTests: XCTestCase {

    private func serviceEndpoint(_ name: String = "Ryotunes on studio") -> NWEndpoint {
        .service(
            name: name,
            type: "_ryotunes._tcp",
            domain: "local.",
            interface: nil
        )
    }

    private func hostPortEndpoint(host: String = "192.168.1.5", port: UInt16 = 8765) -> NWEndpoint {
        .hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )
    }

    func testDiscoveryStateMapping() {
        XCTAssertEqual(RemoteDiscovery.state(for: .setup), .searching)
        XCTAssertEqual(RemoteDiscovery.state(for: .ready), .ready)
        XCTAssertEqual(RemoteDiscovery.state(for: .cancelled), .idle)
        XCTAssertEqual(RemoteDiscovery.state(for: .failed(.posix(.EACCES))), .denied)
        XCTAssertEqual(RemoteDiscovery.state(for: .waiting(.posix(.EPERM))), .denied)
        XCTAssertEqual(RemoteDiscovery.state(for: .waiting(.posix(.EINVAL))), .searching)

        if case .failed(let message) = RemoteDiscovery.state(for: .failed(.posix(.EINVAL))) {
            XCTAssertFalse(message.isEmpty)
        } else {
            XCTFail("expected failed state")
        }
    }

    func testDisplayNameMapping() {
        XCTAssertEqual(RemoteDiscovery.displayName(serviceName: "Ryotunes on studio"), "studio")
        XCTAssertEqual(RemoteDiscovery.displayName(serviceName: "Ryotunes on "), "Ryotunes on ")
        XCTAssertEqual(RemoteDiscovery.displayName(serviceName: "Other Service"), "Other Service")
    }

    func testEndpointMappingAndComputerIdentity() {
        let service = serviceEndpoint()
        XCTAssertEqual(RemoteDiscovery.serviceName(from: service), "Ryotunes on studio")
        XCTAssertNil(RemoteDiscovery.hostPort(from: service))

        let computer = RemoteDiscovery.makeComputer(endpoint: service)
        XCTAssertEqual(computer.name, "studio")
        XCTAssertTrue(computer.id.contains("Ryotunes on studio"))
        XCTAssertEqual(computer, RemoteDiscovery.makeComputer(endpoint: service))

        let manual = hostPortEndpoint()
        let hostPort = RemoteDiscovery.hostPort(from: manual)
        XCTAssertEqual(hostPort?.host, "192.168.1.5")
        XCTAssertEqual(hostPort?.port ?? -1, 8765)
        XCTAssertNil(RemoteDiscovery.serviceName(from: manual))
    }
}
