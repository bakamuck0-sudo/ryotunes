import Foundation
import Network

// MARK: - Transport seam

/// Byte-stream transport used by `RemoteConnection`. The production
/// implementation wraps `NWConnection`; tests inject an in-memory stub.
protocol RemoteTransport: Sendable {
    func connect(to endpoint: NWEndpoint) async throws
    func send(_ data: Data) async throws
    func receive() async throws -> Data?
    func cancel() async
}

// MARK: - NWConnection transport

/// TCP transport over Network.framework, bridging callback APIs with
/// async/await continuations.
final class NWConnectionTransport: RemoteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "dev.ryoku.ryotunes.remote.transport")

    init() {}

    private func currentConnection() -> NWConnection? {
        lock.lock()
        defer { lock.unlock() }
        return connection
    }

    private func setConnection(_ connection: NWConnection?) {
        lock.lock()
        self.connection = connection
        lock.unlock()
    }

    func connect(to endpoint: NWEndpoint) async throws {
        let connection = NWConnection(to: endpoint, using: NWParameters.tcp)
        setConnection(connection)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = RemoteContinuationBox(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume()
                case .failed(let error):
                    box.fail(error)
                case .waiting(let error):
                    box.fail(error)
                case .cancelled:
                    box.fail(RemoteError.disconnected("The connection was cancelled."))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        guard let connection = currentConnection() else {
            throw RemoteError.disconnected("Not connected.")
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func receive() async throws -> Data? {
        guard let connection = currentConnection() else {
            throw RemoteError.disconnected("Not connected.")
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    func cancel() async {
        let connection = currentConnection()
        setConnection(nil)
        connection?.cancel()
    }
}

/// Resumes a checked continuation at most once from Network.framework's
/// repeated state callbacks.
private final class RemoteContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }

    func fail(_ error: Error) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(throwing: error)
    }
}

// MARK: - NDJSON connection

/// One authenticated-or-pairing NDJSON connection to the computer. Owns
/// request/response correlation, timeouts, framing and the event stream.
/// A `RemoteConnection` is single-use: create a new one per connect attempt.
actor RemoteConnection {
    typealias TransportFactory = @Sendable () -> any RemoteTransport

    nonisolated let events: AsyncStream<RemoteEvent>

    private let eventContinuation: AsyncStream<RemoteEvent>.Continuation
    private let transportFactory: TransportFactory
    private var transport: (any RemoteTransport)?
    private var framer = RemoteLineFramer()
    private var nextID: UInt64 = 0
    private var pending: [UInt64: CheckedContinuation<JSONValue, Error>] = [:]
    private var pendingTimeouts: [UInt64: Task<Void, Never>] = [:]
    private var receiveTask: Task<Void, Never>?
    private var connected = false
    private var finished = false

    init(transportFactory: @escaping TransportFactory = { NWConnectionTransport() }) {
        var continuation: AsyncStream<RemoteEvent>.Continuation!
        let stream = AsyncStream<RemoteEvent> { continuation = $0 }
        self.events = stream
        self.eventContinuation = continuation
        self.transportFactory = transportFactory
    }

    // MARK: - Connect / close

    func connect(to endpoint: NWEndpoint) async throws {
        guard transport == nil, !finished else {
            throw RemoteError.disconnected("The connection is already open or closed.")
        }
        let activeTransport = transportFactory()
        transport = activeTransport
        framer = RemoteLineFramer()
        connected = true
        do {
            try await activeTransport.connect(to: endpoint)
        } catch {
            let mapped = Self.mapTransportError(error)
            shutdown(error: mapped)
            throw mapped
        }
        receiveTask = Task { [weak self] in
            guard let self else { return }
            await self.readLoop()
        }
    }

    func connect(host: String, port: UInt16) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw RemoteError.connection("That port is not valid.")
        }
        try await connect(to: .hostPort(host: NWEndpoint.Host(host), port: nwPort))
    }

    func close() {
        shutdown(error: RemoteError.disconnected("Disconnected."))
    }

    // MARK: - Handshake

    func pair(code: String, deviceName: String) async throws -> RemotePairResult {
        let value = try await request(
            method: "remote_pair",
            params: .object([
                "code": .string(code),
                "deviceName": .string(deviceName)
            ])
        )
        do {
            return try value.decode(RemotePairResult.self)
        } catch {
            throw RemoteError.invalidResponse("The computer sent an unexpected pairing reply.")
        }
    }

    func auth(token: String) async throws -> RemoteHello {
        let value = try await request(
            method: "remote_auth",
            params: .object(["token": .string(token)])
        )
        do {
            return try value.decode(RemoteHello.self)
        } catch {
            throw RemoteError.invalidResponse("The computer sent an unexpected authentication reply.")
        }
    }

    // MARK: - RPC

    func request(method: String, params: JSONValue = .null, timeout: TimeInterval = 15) async throws -> JSONValue {
        guard connected, let activeTransport = transport else {
            throw RemoteError.disconnected("Not connected to the computer.")
        }
        nextID += 1
        let id = nextID
        let line: Data
        do {
            line = try RemoteWireCodec.encodeRequest(RemoteRequest(id: id, method: method, params: params))
        } catch {
            throw RemoteError.framing("Could not encode the request.")
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            pending[id] = continuation
            let delay = UInt64(max(0.001, timeout) * 1_000_000_000)
            let timeoutTask = Task.detached { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
                await self?.failPending(id: id, error: RemoteError.timeout("The computer did not respond."))
            }
            pendingTimeouts[id] = timeoutTask
            Task.detached { [weak self] in
                do {
                    try await activeTransport.send(line)
                } catch {
                    let mapped = Self.mapTransportError(error)
                    await self?.failPending(id: id, error: mapped)
                }
            }
        }
    }

    // MARK: - Receive loop

    private func readLoop() async {
        while !Task.isCancelled {
            guard let activeTransport = transport, connected else { return }
            let chunk: Data?
            do {
                chunk = try await activeTransport.receive()
            } catch {
                if Task.isCancelled { return }
                shutdown(error: Self.mapTransportError(error))
                return
            }
            guard let chunk else {
                shutdown(error: RemoteError.disconnected("The computer closed the connection."))
                return
            }
            if chunk.isEmpty { continue }
            let lines = framer.append(chunk)
            if framer.overflowed {
                shutdown(error: RemoteError.framing("The computer sent a message that is too large."))
                return
            }
            for line in lines {
                if Task.isCancelled { return }
                do {
                    let incoming = try RemoteWireCodec.decodeIncoming(line)
                    switch incoming {
                    case .response(let response):
                        resolve(response)
                    case .event(let event):
                        eventContinuation.yield(RemoteEvent.decode(event))
                    }
                } catch {
                    let remoteError = (error as? RemoteError)
                        ?? RemoteError.framing("The computer sent a malformed message.")
                    shutdown(error: remoteError)
                    return
                }
                if finished { return }
            }
        }
    }

    private func resolve(_ response: RemoteResponse) {
        guard let continuation = pending.removeValue(forKey: response.id) else { return }
        pendingTimeouts.removeValue(forKey: response.id)?.cancel()
        if let error = response.error {
            continuation.resume(throwing: RemoteError.map(error))
        } else {
            continuation.resume(returning: response.result ?? .null)
        }
    }

    private func failPending(id: UInt64, error: RemoteError) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        pendingTimeouts.removeValue(forKey: id)?.cancel()
        continuation.resume(throwing: error)
    }

    private func shutdown(error: RemoteError) {
        guard !finished else { return }
        finished = true
        connected = false
        let activeTransport = transport
        transport = nil
        if let activeTransport {
            Task.detached {
                await activeTransport.cancel()
            }
        }
        receiveTask?.cancel()
        receiveTask = nil
        let continuations = pending
        pending.removeAll()
        for task in pendingTimeouts.values {
            task.cancel()
        }
        pendingTimeouts.removeAll()
        for (_, continuation) in continuations {
            continuation.resume(throwing: error)
        }
        eventContinuation.finish()
    }

    private static func mapTransportError(_ error: Error) -> RemoteError {
        if let remote = error as? RemoteError {
            return remote
        }
        let message = error.localizedDescription
        return .connection(message.isEmpty ? "The connection failed." : message)
    }
}
