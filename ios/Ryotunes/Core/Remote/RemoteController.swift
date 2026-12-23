import Foundation
import Network
import Observation
import UIKit

/// Connection lifecycle state for the Remote place.
enum RemoteConnectionState: Equatable, Sendable {
    case idle
    case discovering
    case connecting
    case connected
    case unauthorized(String)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var message: String? {
        switch self {
        case .unauthorized(let message), .failed(let message):
            return message
        default:
            return nil
        }
    }
}

/// Persisted pairing record stored under settings key `remote_pairing`.
/// For Bonjour pairings `host` may be the advertised service instance name
/// with `port == 0`; manual pairings store the entered host and port.
struct RemotePairing: Codable, Equatable, Sendable {
    let name: String
    let host: String
    let port: Int
    let token: String
}

/// Phone-side controller for controlling Ryotunes on the computer over the
/// LAN. Owns discovery, one live connection, pairing persistence and the
/// mirrored observable playback/queue state.
@MainActor
@Observable
final class RemoteController {
    static let pairingKey = "remote_pairing"

    // MARK: - Observable state

    private(set) var connectionState: RemoteConnectionState = .idle
    private(set) var computerName: String?
    private(set) var pairing: RemotePairing?
    private(set) var nowPlaying: RemoteNowPlaying?
    private(set) var nowPlayingTrack: RemotePlaybackTrack?
    private(set) var isPlaying: Bool = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var volume: Int = 100
    private(set) var shuffle: Bool = false
    private(set) var repeatMode: RepeatMode = .off
    private(set) var stopAfterCurrent: Bool = false
    private(set) var provider: ProviderID = .youtube
    private(set) var queue: [RemoteTrack] = []
    private(set) var queueCurrentIndex: Int = -1
    private(set) var queuePlayedFrom: Int = 0
    private(set) var queueSourceName: String?
    private(set) var searchResults = RemoteSearchResults()
    private(set) var homeFeed: RemoteFeed?
    private(set) var playlistPage: RemotePlaylistPage?
    private(set) var albumPage: RemotePlaylistPage?
    private(set) var artistPage: RemoteArtistPage?
    private(set) var lyrics: RemoteLyrics?
    private(set) var libraryRevision: Int = 0
    private(set) var lastLibraryChangeID: String?
    private(set) var lastError: String?

    /// Wired by `AppEnvironment`: pauses local playback once a remote
    /// connection is established so audio does not play twice.
    var pauseLocal: (() -> Void)?

    private let settings: SettingsStore
    private let discovery: RemoteDiscovery
    private let makeConnection: () -> RemoteConnection
    private var connection: RemoteConnection?
    private var eventTask: Task<Void, Never>?

    // MARK: - Init

    init(
        settings: SettingsStore,
        discovery: RemoteDiscovery? = nil,
        makeConnection: @escaping () -> RemoteConnection = { RemoteConnection() }
    ) {
        self.settings = settings
        self.discovery = discovery ?? RemoteDiscovery()
        self.makeConnection = makeConnection
        let saved = Self.loadPairing(from: settings)
        self.pairing = saved
        self.computerName = saved?.name
    }

    // MARK: - Derived state

    var isConnected: Bool { connectionState.isConnected }

    var computers: [RemoteComputer] { discovery.computers }

    var discoveryState: RemoteDiscoveryState { discovery.state }

    var isDiscovering: Bool { discoveryState == .searching }

    var hasSavedPairing: Bool { pairing != nil }

    // MARK: - Discovery

    func startDiscovery() {
        guard connectionState != .connected, connectionState != .connecting else { return }
        connectionState = .discovering
        discovery.start()
    }

    func stopDiscovery() {
        discovery.stop()
        if connectionState == .discovering {
            connectionState = .idle
        }
    }

    // MARK: - Pairing persistence

    static func loadPairing(from settings: SettingsStore) -> RemotePairing? {
        guard let raw = settings.string(pairingKey),
              let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(RemotePairing.self, from: data)
    }

    private func savePairing(_ pairing: RemotePairing) {
        self.pairing = pairing
        guard let data = try? JSONEncoder().encode(pairing),
              let raw = String(data: data, encoding: .utf8) else {
            return
        }
        try? settings.set(raw, for: Self.pairingKey)
    }

    private func clearSavedPairing() {
        pairing = nil
        try? settings.set(nil, for: Self.pairingKey)
    }

    // MARK: - Connecting

    /// Pairs with a discovered computer, saves the token and subscribes.
    func pair(code: String, computer: RemoteComputer) async {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        connectionState = .connecting
        lastError = nil
        discovery.stop()
        await tearDownConnection()
        let connection = makeConnection()
        self.connection = connection
        do {
            try await connection.connect(to: computer.endpoint)
            let result = try await connection.pair(code: trimmedCode, deviceName: Self.deviceName)
            let address = Self.savedAddress(for: computer)
            let name = result.name.isEmpty ? computer.name : result.name
            let saved = RemotePairing(name: name, host: address.host, port: address.port, token: result.token)
            savePairing(saved)
            computerName = name
            try await completeConnect(connection: connection, pairing: saved)
        } catch {
            await handleConnectFailure(error, connection: connection)
        }
    }

    /// Pairs with a manually entered host/port and pairing code.
    func connectManual(host: String, port: Int, code: String) async {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, (1...65535).contains(port) else {
            connectionState = .failed("Enter the computer's address and port.")
            return
        }
        connectionState = .connecting
        lastError = nil
        discovery.stop()
        await tearDownConnection()
        let connection = makeConnection()
        self.connection = connection
        do {
            try await connection.connect(host: trimmedHost, port: UInt16(port))
            let result = try await connection.pair(code: trimmedCode, deviceName: Self.deviceName)
            let name = result.name.isEmpty ? trimmedHost : result.name
            let saved = RemotePairing(name: name, host: trimmedHost, port: port, token: result.token)
            savePairing(saved)
            computerName = name
            try await completeConnect(connection: connection, pairing: saved)
        } catch {
            await handleConnectFailure(error, connection: connection)
        }
    }

    /// Reconnects using the saved token (launch / Remote place appear).
    func connectSaved() async {
        guard let saved = Self.loadPairing(from: settings) else {
            pairing = nil
            computerName = nil
            connectionState = .idle
            return
        }
        pairing = saved
        computerName = saved.name
        connectionState = .connecting
        lastError = nil
        discovery.stop()
        await tearDownConnection()
        let connection = makeConnection()
        self.connection = connection
        do {
            if saved.port > 0 && saved.port <= 65535 {
                try await connection.connect(host: saved.host, port: UInt16(saved.port))
            } else if !saved.host.isEmpty {
                let endpoint = NWEndpoint.service(
                    name: saved.host,
                    type: "_ryotunes._tcp",
                    domain: "local.",
                    interface: nil
                )
                try await connection.connect(to: endpoint)
            } else {
                throw RemoteError.connection("The saved computer address is missing.")
            }
            let hello = try await connection.auth(token: saved.token)
            let name = hello.name.isEmpty ? saved.name : hello.name
            let updated = RemotePairing(name: name, host: saved.host, port: saved.port, token: saved.token)
            computerName = name
            try await completeConnect(connection: connection, pairing: updated)
        } catch {
            await handleConnectFailure(error, connection: connection)
        }
    }

    private func completeConnect(connection: RemoteConnection, pairing: RemotePairing?) async throws {
        let value = try await connection.request(
            method: "subscribe",
            params: .object(["events": .array([])])
        )
        let snapshot: RemoteSnapshot
        do {
            snapshot = try value.decode(RemoteSnapshot.self)
        } catch {
            throw RemoteError.invalidResponse("The computer sent an unexpected snapshot.")
        }
        if let pairing {
            savePairing(pairing)
        } else {
            self.pairing = Self.loadPairing(from: settings)
        }
        apply(snapshot)
        startEventTask(for: connection)
        connectionState = .connected
        lastError = nil
        pauseLocal?()
    }

    private func handleConnectFailure(_ error: Error, connection: RemoteConnection) async {
        let remoteError = (error as? RemoteError) ?? RemoteError.connection(error.localizedDescription)
        DiagLog.shared.warn(source: "remote", target: "connect", remoteError.message)
        if let current = self.connection, current === connection {
            self.connection = nil
        }
        await connection.close()
        switch remoteError {
        case .unauthorized(let message):
            clearSavedPairing()
            computerName = nil
            connectionState = .unauthorized(message)
            lastError = message
        default:
            connectionState = .failed(remoteError.message)
            lastError = remoteError.message
        }
    }

    private func startEventTask(for connection: RemoteConnection) {
        eventTask?.cancel()
        let stream = connection.events
        eventTask = Task { @MainActor [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                self?.apply(event)
            }
            guard let self else { return }
            if Task.isCancelled { return }
            if let current = self.connection, current === connection, self.connectionState == .connected {
                self.connection = nil
                self.connectionState = .failed("The computer closed the connection.")
            }
        }
    }

    private func tearDownConnection() async {
        eventTask?.cancel()
        eventTask = nil
        let active = connection
        connection = nil
        if let active {
            await active.close()
        }
    }

    /// Disconnects from the computer but keeps the saved pairing for reconnect.
    func disconnect() {
        eventTask?.cancel()
        eventTask = nil
        let active = connection
        connection = nil
        if let active {
            Task { await active.close() }
        }
        connectionState = .idle
        lastError = nil
        resetRemoteState()
        computerName = pairing?.name
    }

    /// Disconnects and deletes the saved pairing/token.
    func forget() {
        clearSavedPairing()
        computerName = nil
        disconnect()
        connectionState = .idle
        lastError = nil
        discovery.stop()
    }

    private func resetRemoteState() {
        nowPlaying = nil
        nowPlayingTrack = nil
        isPlaying = false
        position = 0
        duration = 0
        volume = 100
        shuffle = false
        repeatMode = .off
        stopAfterCurrent = false
        provider = .youtube
        queue = []
        queueCurrentIndex = -1
        queuePlayedFrom = 0
        queueSourceName = nil
        searchResults = RemoteSearchResults()
        homeFeed = nil
        playlistPage = nil
        albumPage = nil
        artistPage = nil
        lyrics = nil
        lastLibraryChangeID = nil
    }

    // MARK: - Snapshot and events

    @discardableResult
    func refreshSnapshot() async -> Bool {
        do {
            let value = try await perform("subscribe", params: .object(["events": .array([])]))
            let snapshot = try decodeResult(RemoteSnapshot.self, from: value, message: "The computer sent an unexpected snapshot.")
            apply(snapshot)
            lastError = nil
            return true
        } catch {
            await handleActionError(error)
            return false
        }
    }

    func apply(_ snapshot: RemoteSnapshot) {
        nowPlayingTrack = snapshot.playback.now
        isPlaying = !snapshot.playback.paused
        position = snapshot.playback.position
        duration = snapshot.playback.duration
        volume = snapshot.playback.volume
        stopAfterCurrent = snapshot.playback.stopAfterCurrent
        provider = snapshot.provider
        applyQueue(snapshot.queue)
        nowPlaying = makeNowPlaying(snapshot.playback.now)
        if duration <= 0, let track = snapshot.playback.now, track.durationSeconds > 0 {
            duration = track.durationSeconds
        }
    }

    func apply(_ event: RemoteEvent) {
        switch event {
        case .position(let value):
            position = value
        case .duration(let value):
            duration = value
        case .playbackState(let state):
            isPlaying = state.isPlaying
        case .nowPlaying(let track):
            nowPlayingTrack = track
            nowPlaying = makeNowPlaying(track)
            if let track, duration <= 0, track.durationSeconds > 0 {
                duration = track.durationSeconds
            }
        case .queueChanged(let snapshot):
            applyQueue(snapshot)
            if nowPlayingTrack != nil {
                nowPlaying = makeNowPlaying(nowPlayingTrack)
            }
        case .queueIndex(let index):
            queueCurrentIndex = index.currentIndex
            queuePlayedFrom = index.playedFrom
            shuffle = index.shuffle
            repeatMode = index.repeatMode
            queueSourceName = index.sourceName
            if let current = index.current,
               queue.indices.contains(index.currentIndex),
               queue[index.currentIndex].videoID == current.videoID {
                queue[index.currentIndex] = current
            }
            if nowPlayingTrack != nil {
                nowPlaying = makeNowPlaying(nowPlayingTrack)
            }
        case .volume(let value):
            volume = value
        case .stopAfterCurrent(let enabled):
            stopAfterCurrent = enabled
        case .providerChanged(let newProvider):
            provider = newProvider
        case .libraryChanged(let id):
            lastLibraryChangeID = id
            libraryRevision += 1
        case .unknown:
            break
        }
    }

    private func applyQueue(_ snapshot: RemoteQueueSnapshot) {
        queue = snapshot.items
        queueCurrentIndex = snapshot.currentIndex
        queuePlayedFrom = snapshot.playedFrom
        shuffle = snapshot.shuffle
        repeatMode = snapshot.repeatMode
        queueSourceName = snapshot.sourceName
    }

    private func makeNowPlaying(_ track: RemotePlaybackTrack?) -> RemoteNowPlaying? {
        guard let track else { return nil }
        let album = queue.first(where: { $0.videoID == track.videoID })?.album
        return RemoteNowPlaying(track: track, album: album)
    }

    // MARK: - Playback actions

    @discardableResult
    func play(track: RemoteTrack) async -> Bool {
        await sendAction("play", params: .object(["item": track.jsonValue]))
    }

    @discardableResult
    func playQueue(tracks: [RemoteTrack], startIndex: Int = 0, sourceName: String? = nil) async -> Bool {
        guard !tracks.isEmpty else { return false }
        let clampedStart = max(0, min(startIndex, tracks.count - 1))
        var params: [String: JSONValue] = [
            "items": .array(tracks.map(\.jsonValue)),
            "start": .number(Double(clampedStart))
        ]
        if let sourceName, !sourceName.isEmpty {
            params["sourceName"] = .string(sourceName)
        }
        return await sendAction("play_playlist", params: .object(params))
    }

    @discardableResult
    func togglePause() async -> Bool {
        await sendAction("toggle_pause")
    }

    @discardableResult
    func next() async -> Bool {
        await sendAction("next_track")
    }

    @discardableResult
    func previous() async -> Bool {
        await sendAction("prev_track")
    }

    @discardableResult
    func seek(to seconds: Double) async -> Bool {
        await sendAction("seek", params: .object(["position": .number(max(0, seconds))]))
    }

    @discardableResult
    func setVolume(_ volume: Int) async -> Bool {
        let clamped = min(max(volume, 0), 100)
        return await sendAction("set_volume", params: .object(["volume": .number(Double(clamped))]))
    }

    @discardableResult
    func toggleShuffle() async -> Bool {
        await sendAction("toggle_shuffle")
    }

    @discardableResult
    func setRepeat(_ mode: RepeatMode) async -> Bool {
        await sendAction("set_repeat", params: .object(["mode": .string(mode.rawValue)]))
    }

    @discardableResult
    func toggleStopAfterCurrent() async -> Bool {
        await sendAction("set_stop_after_current", params: .object(["enabled": .bool(!stopAfterCurrent)]))
    }

    // MARK: - Queue actions

    @discardableResult
    func playQueueEntry(at index: Int) async -> Bool {
        await sendAction("play_index", params: .object(["index": .number(Double(index))]))
    }

    @discardableResult
    func removeFromQueue(at index: Int) async -> Bool {
        await sendAction("remove_from_queue", params: .object(["index": .number(Double(index))]))
    }

    @discardableResult
    func moveInQueue(from: Int, to: Int) async -> Bool {
        await sendAction("move_in_queue", params: .object([
            "from": .number(Double(from)),
            "to": .number(Double(to))
        ]))
    }

    @discardableResult
    func clearUpcoming() async -> Bool {
        await sendAction("clear_queued")
    }

    @discardableResult
    func addToQueue(_ tracks: [RemoteTrack]) async -> Bool {
        guard !tracks.isEmpty else { return false }
        return await sendAction("add_to_queue", params: .object([
            "items": .array(tracks.map(\.jsonValue))
        ]))
    }

    @discardableResult
    func addToQueue(_ track: RemoteTrack) async -> Bool {
        await addToQueue([track])
    }

    @discardableResult
    func playNext(_ tracks: [RemoteTrack]) async -> Bool {
        guard !tracks.isEmpty else { return false }
        return await sendAction("play_next", params: .object([
            "items": .array(tracks.map(\.jsonValue))
        ]))
    }

    @discardableResult
    func playNext(_ track: RemoteTrack) async -> Bool {
        await playNext([track])
    }

    // MARK: - Browse and search

    @discardableResult
    func search(_ query: String, kind: RemoteSearchKind = .tracks) async -> RemoteSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results = RemoteSearchResults(query: trimmed, kind: kind)
        guard !trimmed.isEmpty else {
            searchResults = results
            return results
        }
        do {
            switch kind {
            case .tracks:
                let value = try await perform("search_page", params: .object(["query": .string(trimmed)]))
                let page = try decodeResult(RemoteSearchPage.self, from: value, message: "The computer sent an unexpected search reply.")
                results.tracks = page.items
            case .albums, .artists, .playlists:
                let value = try await perform("search_cards_page", params: .object([
                    "query": .string(trimmed),
                    "category": .string(kind.rawValue)
                ]))
                let page = try decodeResult(RemoteCardsPage.self, from: value, message: "The computer sent an unexpected search reply.")
                results.cards = page.items
            case .all:
                let value = try await perform("search_all", params: .object(["query": .string(trimmed)]))
                let all = try decodeResult(RemoteSearchAll.self, from: value, message: "The computer sent an unexpected search reply.")
                results.all = all
            }
            searchResults = results
            lastError = nil
            return results
        } catch {
            await handleActionError(error)
            searchResults = results
            return results
        }
    }

    @discardableResult
    func home() async -> RemoteFeed? {
        do {
            let value = try await perform("get_home", params: .object([:]))
            let feed = try decodeResult(RemoteFeed.self, from: value, message: "The computer sent an unexpected home feed.")
            homeFeed = feed
            lastError = nil
            return feed
        } catch {
            await handleActionError(error)
            return nil
        }
    }

    @discardableResult
    func playlist(id: String) async -> RemotePlaylistPage? {
        do {
            let value = try await perform("get_playlist", params: .object(["id": .string(id)]))
            let page = try decodeResult(RemotePlaylistPage.self, from: value, message: "The computer sent an unexpected playlist.")
            playlistPage = page
            lastError = nil
            return page
        } catch {
            await handleActionError(error)
            return nil
        }
    }

    @discardableResult
    func album(id: String) async -> RemotePlaylistPage? {
        do {
            let value = try await perform("get_album", params: .object(["id": .string(id)]))
            let page = try decodeResult(RemotePlaylistPage.self, from: value, message: "The computer sent an unexpected album.")
            albumPage = page
            lastError = nil
            return page
        } catch {
            await handleActionError(error)
            return nil
        }
    }

    @discardableResult
    func artist(id: String) async -> RemoteArtistPage? {
        do {
            let value = try await perform("get_artist", params: .object(["id": .string(id)]))
            let page = try decodeResult(RemoteArtistPage.self, from: value, message: "The computer sent an unexpected artist.")
            artistPage = page
            lastError = nil
            return page
        } catch {
            await handleActionError(error)
            return nil
        }
    }

    @discardableResult
    func lyrics(for track: RemoteTrack) async -> RemoteLyrics? {
        await fetchLyrics(
            videoID: track.videoID,
            title: track.title,
            artists: track.artists,
            album: track.album,
            duration: track.durationSeconds > 0 ? track.durationSeconds : nil
        )
    }

    @discardableResult
    func lyrics(for track: RemotePlaybackTrack) async -> RemoteLyrics? {
        await fetchLyrics(
            videoID: track.videoID,
            title: track.title,
            artists: track.artists,
            album: nil,
            duration: track.durationSeconds > 0 ? track.durationSeconds : nil
        )
    }

    @discardableResult
    func lyrics(for nowPlaying: RemoteNowPlaying) async -> RemoteLyrics? {
        await fetchLyrics(
            videoID: nowPlaying.videoID,
            title: nowPlaying.title,
            artists: nowPlaying.artists.joined(separator: ", "),
            album: nowPlaying.album,
            duration: nowPlaying.duration > 0 ? nowPlaying.duration : nil
        )
    }

    private func fetchLyrics(
        videoID: String,
        title: String,
        artists: String,
        album: String?,
        duration: Double?
    ) async -> RemoteLyrics? {
        var params: [String: JSONValue] = [
            "videoId": .string(videoID),
            "title": .string(title),
            "artists": .string(artists)
        ]
        if let album, !album.isEmpty {
            params["album"] = .string(album)
        }
        if let duration, duration > 0 {
            params["duration"] = .number(duration)
        }
        do {
            let value = try await perform("get_lyrics", params: .object(params))
            if value.isNull {
                lyrics = nil
                lastError = nil
                return nil
            }
            let document = try decodeResult(RemoteLyrics.self, from: value, message: "The computer sent unexpected lyrics.")
            lyrics = document
            lastError = nil
            return document
        } catch {
            await handleActionError(error)
            return nil
        }
    }

    // MARK: - Radio, rating and library

    @discardableResult
    func startRadio(track: RemoteTrack) async -> Bool {
        var params: [String: JSONValue] = [
            "kind": .string("song"),
            "id": .string(track.videoID)
        ]
        if !track.title.isEmpty {
            params["name"] = .string(track.title)
        }
        return await sendAction("start_radio", params: .object(params))
    }

    @discardableResult
    func rate(videoID: String, rating: Rating) async -> Bool {
        await sendAction("rate", params: .object([
            "videoId": .string(videoID),
            "rating": .string(RemoteRating.from(rating).rawValue)
        ]))
    }

    @discardableResult
    func rate(track: RemoteTrack, rating: Rating) async -> Bool {
        await rate(videoID: track.videoID, rating: rating)
    }

    @discardableResult
    func rate(track: RemotePlaybackTrack, rating: Rating) async -> Bool {
        await rate(videoID: track.videoID, rating: rating)
    }

    @discardableResult
    func rate(track: RemoteNowPlaying, rating: Rating) async -> Bool {
        await rate(videoID: track.videoID, rating: rating)
    }

    @discardableResult
    func rate(track: RemoteTrack, rating: RemoteRating) async -> Bool {
        await sendAction("rate", params: .object([
            "videoId": .string(track.videoID),
            "rating": .string(rating.rawValue)
        ]))
    }

    @discardableResult
    func createPlaylist(title: String) async -> String? {
        do {
            let value = try await perform("create_playlist", params: .object(["title": .string(title)]))
            lastError = nil
            return value.stringValue
        } catch {
            await handleActionError(error)
            return nil
        }
    }

    @discardableResult
    func addToPlaylist(playlistID: String, track: RemoteTrack) async -> Bool {
        await sendAction("add_to_playlist", params: .object([
            "playlistId": .string(playlistID),
            "videoId": .string(track.videoID)
        ]))
    }

    @discardableResult
    func removeFromPlaylist(playlistID: String, track: RemoteTrack, setVideoID: String? = nil) async -> Bool {
        var params: [String: JSONValue] = [
            "playlistId": .string(playlistID),
            "videoId": .string(track.videoID)
        ]
        if let resolved = setVideoID ?? track.setVideoID, !resolved.isEmpty {
            params["setVideoId"] = .string(resolved)
        }
        return await sendAction("remove_from_playlist", params: .object(params))
    }

    @discardableResult
    func removeFromPlaylist(playlistID: String, videoID: String, setVideoID: String? = nil) async -> Bool {
        var params: [String: JSONValue] = [
            "playlistId": .string(playlistID),
            "videoId": .string(videoID)
        ]
        if let setVideoID, !setVideoID.isEmpty {
            params["setVideoId"] = .string(setVideoID)
        }
        return await sendAction("remove_from_playlist", params: .object(params))
    }

    @discardableResult
    func setAlbumSaved(albumID: String, saved: Bool) async -> Bool {
        await sendAction("set_album_saved", params: .object([
            "playlistId": .string(albumID),
            "saved": .bool(saved)
        ]))
    }

    @discardableResult
    func setProvider(_ provider: ProviderID) async -> Bool {
        do {
            let value = try await perform("set_provider", params: .object([
                "provider": .string(provider.rawValue)
            ]))
            if let result = try? value.decode(RemoteProviderResult.self) {
                self.provider = result.provider
            } else {
                self.provider = provider
            }
            lastError = nil
            return true
        } catch {
            await handleActionError(error)
            return false
        }
    }

    @discardableResult
    func setProvider(_ id: String) async -> Bool {
        await setProvider(ProviderID(rawValue: id) ?? .youtube)
    }

    // MARK: - RPC plumbing

    private func perform(_ method: String, params: JSONValue = .null) async throws -> JSONValue {
        guard let connection, connectionState == .connected else {
            throw RemoteError.disconnected("Not connected to a computer.")
        }
        return try await connection.request(method: method, params: params)
    }

    @discardableResult
    private func sendAction(_ method: String, params: JSONValue = .null) async -> Bool {
        do {
            _ = try await perform(method, params: params)
            lastError = nil
            return true
        } catch {
            await handleActionError(error)
            return false
        }
    }

    private func decodeResult<T: Decodable>(_ type: T.Type, from value: JSONValue, message: String) throws -> T {
        do {
            return try value.decode(type)
        } catch {
            throw RemoteError.invalidResponse(message)
        }
    }

    private func handleActionError(_ error: Error) async {
        let remoteError = (error as? RemoteError) ?? RemoteError.connection(error.localizedDescription)
        DiagLog.shared.warn(source: "remote", target: "action", remoteError.message)
        switch remoteError {
        case .unauthorized(let message):
            clearSavedPairing()
            computerName = nil
            connectionState = .unauthorized(message)
            lastError = message
            await tearDownConnection()
        case .disconnected(let message), .connection(let message), .framing(let message):
            lastError = message
            if connectionState == .connected {
                connectionState = .failed(message)
            }
            await tearDownConnection()
        case .timeout(let message), .server(_, let message), .invalidResponse(let message):
            lastError = message
        }
    }

    private static var deviceName: String {
        let name = UIDevice.current.name
        return name.isEmpty ? "iPhone" : name
    }

    private static func savedAddress(for computer: RemoteComputer) -> (host: String, port: Int) {
        if let hostPort = RemoteDiscovery.hostPort(from: computer.endpoint) {
            return hostPort
        }
        if let service = RemoteDiscovery.serviceName(from: computer.endpoint) {
            return (service, 0)
        }
        return ("", 0)
    }
}
