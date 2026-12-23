import Foundation
import Network
import XCTest
@testable import Ryotunes

// MARK: - Test helpers

private func remoteTestJSON(_ string: String) -> JSONValue {
    (try? JSONDecoder().decode(JSONValue.self, from: Data(string.utf8))) ?? .null
}

private func remoteTestResponseLine(id: UInt64, result: JSONValue? = nil, error: RemoteWireError? = nil) -> Data {
    let response = RemoteResponse(id: id, result: result, error: error)
    return (try? RemoteWireCodec.encodeLine(response)) ?? Data()
}

private func remoteTestEventLine(_ event: String, data: JSONValue) -> Data {
    let wire = RemoteWireEvent(event: event, data: data)
    return (try? RemoteWireCodec.encodeLine(wire)) ?? Data()
}

private func remoteTestTrack() -> RemoteTrack {
    RemoteTrack(
        videoID: "yt:2",
        title: "Second",
        artists: "Artist",
        album: "Album",
        duration: "2:00",
        thumbnail: "https://example.com/2.jpg",
        setVideoID: "sv2"
    )
}

private func remoteTestComputer() -> RemoteComputer {
    RemoteComputer(
        id: "test-computer",
        name: "Studio",
        endpoint: .hostPort(
            host: NWEndpoint.Host("192.168.1.30"),
            port: NWEndpoint.Port(rawValue: 8765)!
        )
    )
}

private let remoteSnapshotJSON = """
{
  "playback": {
    "now": {
      "isUpload": false,
      "videoId": "yt:1",
      "title": "Remote Song",
      "artists": "Artist One",
      "artistId": null,
      "artistRuns": null,
      "thumbnail": "https://example.com/cover.jpg",
      "duration": "3:00",
      "streamClient": "WEB_REMIX",
      "rating": "like"
    },
    "paused": false,
    "position": 30,
    "duration": 180,
    "volume": 65,
    "stopAfterCurrent": false
  },
  "queue": {
    "items": [
      {
        "video_id": "yt:1",
        "title": "Remote Song",
        "artists": "Artist One",
        "album": "Remote Album",
        "queued": false,
        "queued_end": false,
        "autoplay": false,
        "is_video": false,
        "is_upload": false,
        "explicit": false
      }
    ],
    "currentIndex": 0,
    "playedFrom": 0,
    "shuffle": false,
    "repeat": "off",
    "sourceName": "Remote Mix"
  },
  "provider": "youtube",
  "settings": {"quality": "HIGH"}
}
"""

/// In-memory transport that records requests and replies from a scripted
/// handler. Tests can also push unsolicited event lines.
private actor StubTransport: RemoteTransport {
    private var incoming: [Data] = []
    private var waiters: [CheckedContinuation<Data?, Error>] = []
    private var closed = false
    private var recorded: [RemoteRequest] = []
    private var handler: (@Sendable (RemoteRequest) -> [Data])?
    private var connectError: Error?

    func setHandler(_ handler: @escaping @Sendable (RemoteRequest) -> [Data]) {
        self.handler = handler
    }

    func setConnectError(_ error: Error?) {
        connectError = error
    }

    func enqueue(_ data: Data) {
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.resume(returning: data)
        } else {
            incoming.append(data)
        }
    }

    func closeIncoming() {
        closed = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: nil)
        }
    }

    func requests() -> [RemoteRequest] { recorded }

    func resetRequests() { recorded.removeAll() }

    func connect(to endpoint: NWEndpoint) async throws {
        if let connectError {
            throw connectError
        }
    }

    func send(_ data: Data) async throws {
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n") {
            let lineData = Data(line.utf8)
            guard let request = try? RemoteWireCodec.decodeRequest(lineData) else { continue }
            recorded.append(request)
            if let handler {
                for response in handler(request) {
                    enqueue(response)
                }
            }
        }
    }

    func receive() async throws -> Data? {
        if !incoming.isEmpty {
            return incoming.removeFirst()
        }
        if closed {
            return nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func cancel() async {
        closed = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: nil)
        }
    }
}

final class RemoteControllerTests: XCTestCase {

    @MainActor
    private func makeController(settings: SettingsStore, stub: StubTransport) -> RemoteController {
        RemoteController(
            settings: settings,
            discovery: RemoteDiscovery(),
            makeConnection: {
                RemoteConnection(transportFactory: { stub })
            }
        )
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    private func connectController(
        settings: SettingsStore,
        stub: StubTransport,
        token: String
    ) async throws -> RemoteController {
        let saved = RemotePairing(name: "Studio", host: "192.168.1.30", port: 8765, token: token)
        let encoded = try JSONEncoder().encode(saved)
        try settings.set(String(decoding: encoded, as: UTF8.self), for: RemoteController.pairingKey)
        let snapshot = remoteTestJSON(remoteSnapshotJSON)
        let hello = remoteTestJSON("{\"ok\":true,\"protocol\":1,\"name\":\"Studio\"}")
        await stub.setHandler { request in
            switch request.method {
            case "remote_auth":
                return [remoteTestResponseLine(id: request.id, result: hello)]
            case "subscribe":
                return [remoteTestResponseLine(id: request.id, result: snapshot)]
            default:
                return [remoteTestResponseLine(id: request.id, result: .null)]
            }
        }
        let controller = makeController(settings: settings, stub: stub)
        await controller.connectSaved()
        XCTAssertEqual(controller.connectionState, .connected)
        return controller
    }

    // MARK: - Pairing and reconnect

    @MainActor
    func testPairSavesPairingAppliesSnapshotAndPausesLocal() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let token = String(repeating: "a", count: 64)
        let snapshot = remoteTestJSON(remoteSnapshotJSON)
        let pairResult = remoteTestJSON("{\"token\":\"\(token)\",\"protocol\":1,\"name\":\"Studio\"}")
        await stub.setHandler { request in
            switch request.method {
            case "remote_pair":
                return [remoteTestResponseLine(id: request.id, result: pairResult)]
            case "subscribe":
                return [remoteTestResponseLine(id: request.id, result: snapshot)]
            default:
                return [remoteTestResponseLine(id: request.id, result: .null)]
            }
        }
        let controller = makeController(settings: settings, stub: stub)
        var paused = false
        controller.pauseLocal = { paused = true }

        await controller.pair(code: "ABCD-EFGH", computer: remoteTestComputer())

        XCTAssertEqual(controller.connectionState, .connected)
        XCTAssertTrue(controller.isConnected)
        XCTAssertEqual(controller.computerName, "Studio")
        XCTAssertEqual(controller.nowPlaying?.title, "Remote Song")
        XCTAssertEqual(controller.nowPlaying?.artist, "Artist One")
        XCTAssertEqual(controller.nowPlaying?.album, "Remote Album")
        XCTAssertEqual(controller.nowPlaying?.artworkURL?.absoluteString, "https://example.com/cover.jpg")
        XCTAssertEqual(controller.nowPlaying?.duration ?? -1, 180)
        XCTAssertTrue(controller.isPlaying)
        XCTAssertEqual(controller.position, 30)
        XCTAssertEqual(controller.duration, 180)
        XCTAssertEqual(controller.volume, 65)
        XCTAssertEqual(controller.queue.count, 1)
        XCTAssertEqual(controller.queueCurrentIndex, 0)
        XCTAssertEqual(controller.queueSourceName, "Remote Mix")
        XCTAssertTrue(paused)

        let raw = try XCTUnwrap(settings.string(RemoteController.pairingKey))
        let saved = try JSONDecoder().decode(RemotePairing.self, from: Data(raw.utf8))
        XCTAssertEqual(saved.name, "Studio")
        XCTAssertEqual(saved.host, "192.168.1.30")
        XCTAssertEqual(saved.port, 8765)
        XCTAssertEqual(saved.token, token)

        let requests = await stub.requests()
        XCTAssertEqual(requests.map(\.method), ["remote_pair", "subscribe"])
        XCTAssertEqual(requests[0].params["code"]?.stringValue, "ABCD-EFGH")
        XCTAssertNotNil(requests[0].params["deviceName"]?.stringValue)
        XCTAssertEqual(requests[1].params["events"]?.arrayValue?.count, 0)

        controller.disconnect()
    }

    @MainActor
    func testConnectSavedAuthenticatesWithTokenAndAppliesSnapshot() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let token = String(repeating: "b", count: 64)
        let controller = try await connectController(settings: settings, stub: stub, token: token)

        let requests = await stub.requests()
        XCTAssertEqual(requests.map(\.method), ["remote_auth", "subscribe"])
        XCTAssertEqual(requests[0].params["token"]?.stringValue, token)
        XCTAssertEqual(controller.nowPlaying?.title, "Remote Song")
        XCTAssertEqual(controller.queueSourceName, "Remote Mix")

        controller.disconnect()
    }

    @MainActor
    func testConnectSavedUnauthorizedClearsSavedPairing() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let saved = RemotePairing(name: "Studio", host: "192.168.1.30", port: 8765, token: String(repeating: "c", count: 64))
        let encoded = try JSONEncoder().encode(saved)
        try settings.set(String(decoding: encoded, as: UTF8.self), for: RemoteController.pairingKey)

        let stub = StubTransport()
        await stub.setHandler { request in
            if request.method == "remote_auth" {
                return [remoteTestResponseLine(
                    id: request.id,
                    error: RemoteWireError(code: "unauthorized", message: "This phone isn't paired with this computer.")
                )]
            }
            return [remoteTestResponseLine(id: request.id, result: .null)]
        }
        let controller = makeController(settings: settings, stub: stub)
        XCTAssertTrue(controller.hasSavedPairing)
        XCTAssertEqual(controller.computerName, "Studio")

        await controller.connectSaved()

        XCTAssertEqual(controller.connectionState, .unauthorized("This phone isn't paired with this computer."))
        XCTAssertFalse(controller.isConnected)
        XCTAssertNil(controller.pairing)
        XCTAssertNil(controller.computerName)
        XCTAssertNil(settings.string(RemoteController.pairingKey))

        let requests = await stub.requests()
        XCTAssertEqual(requests.map(\.method), ["remote_auth"])
        XCTAssertEqual(requests[0].params["token"]?.stringValue, saved.token)
    }

    @MainActor
    func testConnectManualPairsAndSavesEnteredHostPort() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let token = String(repeating: "m", count: 64)
        let snapshot = remoteTestJSON(remoteSnapshotJSON)
        let pairResult = remoteTestJSON("{\"token\":\"\(token)\",\"protocol\":1,\"name\":\"Desk\"}")
        await stub.setHandler { request in
            switch request.method {
            case "remote_pair":
                return [remoteTestResponseLine(id: request.id, result: pairResult)]
            case "subscribe":
                return [remoteTestResponseLine(id: request.id, result: snapshot)]
            default:
                return [remoteTestResponseLine(id: request.id, result: .null)]
            }
        }
        let controller = makeController(settings: settings, stub: stub)
        await controller.connectManual(host: "192.168.1.44", port: 9000, code: "ABCD-EFGH")

        XCTAssertEqual(controller.connectionState, .connected)
        XCTAssertEqual(controller.computerName, "Desk")
        let raw = try XCTUnwrap(settings.string(RemoteController.pairingKey))
        let saved = try JSONDecoder().decode(RemotePairing.self, from: Data(raw.utf8))
        XCTAssertEqual(saved.name, "Desk")
        XCTAssertEqual(saved.host, "192.168.1.44")
        XCTAssertEqual(saved.port, 9000)
        XCTAssertEqual(saved.token, token)
        controller.disconnect()
    }

    @MainActor
    func testForgetClearsPairingAndDisconnectKeepsIt() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let token = String(repeating: "d", count: 64)
        let controller = try await connectController(settings: settings, stub: stub, token: token)

        controller.disconnect()
        XCTAssertEqual(controller.connectionState, .idle)
        XCTAssertFalse(controller.isConnected)
        XCTAssertTrue(controller.hasSavedPairing)
        XCTAssertEqual(controller.computerName, "Studio")
        XCTAssertNil(controller.nowPlaying)
        XCTAssertTrue(controller.queue.isEmpty)

        controller.forget()
        XCTAssertFalse(controller.hasSavedPairing)
        XCTAssertNil(controller.pairing)
        XCTAssertNil(controller.computerName)
        XCTAssertNil(settings.string(RemoteController.pairingKey))
    }

    // MARK: - Actions

    @MainActor
    func testActionsSendExpectedRPCMethodsAndParams() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let snapshot = remoteTestJSON(remoteSnapshotJSON)
        let hello = remoteTestJSON("{\"ok\":true,\"protocol\":1,\"name\":\"Studio\"}")
        let searchPage = remoteTestJSON("""
        {"items":[{"video_id":"yt:2","title":"Second","artists":"Artist","queued":false,"queued_end":false,"autoplay":false,"is_video":false,"is_upload":false,"explicit":false}],"continuation":null}
        """)
        let cardsPage = remoteTestJSON("""
        {"items":[{"kind":"album","id":"MPRE1","title":"Album"}],"continuation":null}
        """)
        let emptyFeed = remoteTestJSON("{\"chips\":[],\"sections\":[],\"continuation\":null}")
        let playlistPage = remoteTestJSON("{\"title\":\"Page\",\"items\":[]}")
        let artistPage = remoteTestJSON("{\"name\":\"Artist\",\"topSongs\":[],\"sections\":[]}")
        let lyrics = remoteTestJSON("{\"source\":\"LRCLIB\",\"synced\":false,\"instrumental\":false,\"lines\":[]}")
        let providerResult = remoteTestJSON("{\"provider\":\"tidal\"}")

        await stub.setHandler { request in
            switch request.method {
            case "remote_auth":
                return [remoteTestResponseLine(id: request.id, result: hello)]
            case "subscribe":
                return [remoteTestResponseLine(id: request.id, result: snapshot)]
            case "search_page":
                return [remoteTestResponseLine(id: request.id, result: searchPage)]
            case "search_cards_page":
                return [remoteTestResponseLine(id: request.id, result: cardsPage)]
            case "get_home":
                return [remoteTestResponseLine(id: request.id, result: emptyFeed)]
            case "get_playlist", "get_album":
                return [remoteTestResponseLine(id: request.id, result: playlistPage)]
            case "get_artist":
                return [remoteTestResponseLine(id: request.id, result: artistPage)]
            case "get_lyrics":
                return [remoteTestResponseLine(id: request.id, result: lyrics)]
            case "create_playlist":
                return [remoteTestResponseLine(id: request.id, result: .string("PLNEW"))]
            case "set_provider":
                return [remoteTestResponseLine(id: request.id, result: providerResult)]
            default:
                return [remoteTestResponseLine(id: request.id, result: .null)]
            }
        }

        let saved = RemotePairing(name: "Studio", host: "192.168.1.30", port: 8765, token: String(repeating: "e", count: 64))
        let encoded = try JSONEncoder().encode(saved)
        try settings.set(String(decoding: encoded, as: UTF8.self), for: RemoteController.pairingKey)
        let controller = makeController(settings: settings, stub: stub)
        await controller.connectSaved()
        XCTAssertEqual(controller.connectionState, .connected)
        await stub.resetRequests()

        let track = remoteTestTrack()

        let ok1 = await controller.togglePause()
        let ok2 = await controller.next()
        let ok3 = await controller.previous()
        let ok4 = await controller.seek(to: 12.5)
        let ok5 = await controller.setVolume(140)
        let ok6 = await controller.toggleShuffle()
        let ok7 = await controller.setRepeat(.all)
        let ok8 = await controller.toggleStopAfterCurrent()
        let ok9 = await controller.play(track: track)
        let ok10 = await controller.playQueue(tracks: [track], startIndex: 0, sourceName: "Mix")
        let ok11 = await controller.playQueueEntry(at: 1)
        let ok12 = await controller.removeFromQueue(at: 1)
        let ok13 = await controller.moveInQueue(from: 1, to: 0)
        let ok14 = await controller.clearUpcoming()
        let ok15 = await controller.addToQueue(track)
        let ok16 = await controller.playNext(track)
        let ok17 = await controller.startRadio(track: track)
        let ok18 = await controller.rate(track: track, rating: .liked)
        let ok19 = await controller.addToPlaylist(playlistID: "PL1", track: track)
        let ok20 = await controller.removeFromPlaylist(playlistID: "PL1", track: track, setVideoID: "sv2")
        let ok21 = await controller.setAlbumSaved(albumID: "MPRE1", saved: true)
        let ok22 = await controller.setProvider(.tidal)

        for ok in [ok1, ok2, ok3, ok4, ok5, ok6, ok7, ok8, ok9, ok10, ok11, ok12, ok13, ok14, ok15, ok16, ok17, ok18, ok19, ok20, ok21, ok22] {
            XCTAssertTrue(ok)
        }

        let createdID = await controller.createPlaylist(title: "New List")
        XCTAssertEqual(createdID, "PLNEW")
        XCTAssertEqual(controller.provider, .tidal)

        let searchTracks = await controller.search("hello", kind: .tracks)
        XCTAssertEqual(searchTracks.tracks.count, 1)
        XCTAssertEqual(controller.searchResults.tracks.count, 1)
        let searchCards = await controller.search("hello", kind: .albums)
        XCTAssertEqual(searchCards.cards.count, 1)
        XCTAssertEqual(controller.searchResults.cards.count, 1)

        let feed = await controller.home()
        XCTAssertNotNil(feed)
        XCTAssertNotNil(controller.homeFeed)
        let playlist = await controller.playlist(id: "PL1")
        XCTAssertNotNil(playlist)
        XCTAssertNotNil(controller.playlistPage)
        let album = await controller.album(id: "MPRE1")
        XCTAssertNotNil(album)
        XCTAssertNotNil(controller.albumPage)
        let artist = await controller.artist(id: "UC1")
        XCTAssertNotNil(artist)
        XCTAssertNotNil(controller.artistPage)
        let lyricsResult = await controller.lyrics(for: track)
        XCTAssertNotNil(lyricsResult)
        XCTAssertNotNil(controller.lyrics)

        let requests = await stub.requests()
        let methods = requests.map(\.method)
        let expectedMethods = [
            "toggle_pause", "next_track", "prev_track", "seek", "set_volume",
            "toggle_shuffle", "set_repeat", "set_stop_after_current", "play",
            "play_playlist", "play_index", "remove_from_queue", "move_in_queue",
            "clear_queued", "add_to_queue", "play_next", "start_radio", "rate",
            "add_to_playlist", "remove_from_playlist", "set_album_saved",
            "set_provider", "create_playlist", "search_page", "search_cards_page",
            "get_home", "get_playlist", "get_album", "get_artist", "get_lyrics"
        ]
        for method in expectedMethods {
            XCTAssertTrue(methods.contains(method), "missing \(method)")
        }

        func request(_ method: String) -> RemoteRequest? {
            requests.first(where: { $0.method == method })
        }

        XCTAssertEqual(request("seek")?.params["position"]?.doubleValue, 12.5)
        XCTAssertEqual(request("set_volume")?.params["volume"]?.intValue, 100)
        XCTAssertEqual(request("set_repeat")?.params["mode"]?.stringValue, "all")
        XCTAssertEqual(request("set_stop_after_current")?.params["enabled"]?.boolValue, true)
        XCTAssertEqual(request("play")?.params["item"]?["video_id"]?.stringValue, "yt:2")
        XCTAssertEqual(request("play_playlist")?.params["items"]?.arrayValue?.count, 1)
        XCTAssertEqual(request("play_playlist")?.params["start"]?.intValue, 0)
        XCTAssertEqual(request("play_playlist")?.params["sourceName"]?.stringValue, "Mix")
        XCTAssertEqual(request("play_index")?.params["index"]?.intValue, 1)
        XCTAssertEqual(request("remove_from_queue")?.params["index"]?.intValue, 1)
        XCTAssertEqual(request("move_in_queue")?.params["from"]?.intValue, 1)
        XCTAssertEqual(request("move_in_queue")?.params["to"]?.intValue, 0)
        XCTAssertEqual(request("add_to_queue")?.params["items"]?.arrayValue?.count, 1)
        XCTAssertEqual(request("play_next")?.params["items"]?.arrayValue?.count, 1)
        XCTAssertEqual(request("start_radio")?.params["kind"]?.stringValue, "song")
        XCTAssertEqual(request("start_radio")?.params["id"]?.stringValue, "yt:2")
        XCTAssertEqual(request("start_radio")?.params["name"]?.stringValue, "Second")
        XCTAssertEqual(request("rate")?.params["videoId"]?.stringValue, "yt:2")
        XCTAssertEqual(request("rate")?.params["rating"]?.stringValue, "like")
        XCTAssertEqual(request("create_playlist")?.params["title"]?.stringValue, "New List")
        XCTAssertEqual(request("add_to_playlist")?.params["playlistId"]?.stringValue, "PL1")
        XCTAssertEqual(request("add_to_playlist")?.params["videoId"]?.stringValue, "yt:2")
        XCTAssertEqual(request("remove_from_playlist")?.params["setVideoId"]?.stringValue, "sv2")
        XCTAssertEqual(request("set_album_saved")?.params["playlistId"]?.stringValue, "MPRE1")
        XCTAssertEqual(request("set_album_saved")?.params["saved"]?.boolValue, true)
        XCTAssertEqual(request("set_provider")?.params["provider"]?.stringValue, "tidal")
        XCTAssertEqual(request("search_page")?.params["query"]?.stringValue, "hello")
        XCTAssertEqual(request("search_cards_page")?.params["query"]?.stringValue, "hello")
        XCTAssertEqual(request("search_cards_page")?.params["category"]?.stringValue, "albums")
        XCTAssertEqual(request("get_playlist")?.params["id"]?.stringValue, "PL1")
        XCTAssertEqual(request("get_album")?.params["id"]?.stringValue, "MPRE1")
        XCTAssertEqual(request("get_artist")?.params["id"]?.stringValue, "UC1")
        XCTAssertEqual(request("get_lyrics")?.params["videoId"]?.stringValue, "yt:2")
        XCTAssertEqual(request("get_lyrics")?.params["album"]?.stringValue, "Album")
        XCTAssertEqual(request("get_lyrics")?.params["duration"]?.doubleValue, 120)

        controller.disconnect()
    }

    @MainActor
    func testUnauthorizedActionClearsPairing() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let snapshot = remoteTestJSON(remoteSnapshotJSON)
        let hello = remoteTestJSON("{\"ok\":true,\"protocol\":1,\"name\":\"Studio\"}")
        await stub.setHandler { request in
            switch request.method {
            case "remote_auth":
                return [remoteTestResponseLine(id: request.id, result: hello)]
            case "subscribe":
                return [remoteTestResponseLine(id: request.id, result: snapshot)]
            default:
                return [remoteTestResponseLine(
                    id: request.id,
                    error: RemoteWireError(code: "unauthorized", message: "Pair this phone again.")
                )]
            }
        }
        let saved = RemotePairing(name: "Studio", host: "192.168.1.30", port: 8765, token: String(repeating: "f", count: 64))
        let encoded = try JSONEncoder().encode(saved)
        try settings.set(String(decoding: encoded, as: UTF8.self), for: RemoteController.pairingKey)
        let controller = makeController(settings: settings, stub: stub)
        await controller.connectSaved()
        XCTAssertEqual(controller.connectionState, .connected)

        let ok = await controller.togglePause()
        XCTAssertFalse(ok)
        XCTAssertEqual(controller.connectionState, .unauthorized("Pair this phone again."))
        XCTAssertNil(controller.pairing)
        XCTAssertNil(settings.string(RemoteController.pairingKey))
    }

    // MARK: - Events

    @MainActor
    func testEventsFromTransportUpdateObservableState() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let controller = try await connectController(
            settings: settings,
            stub: stub,
            token: String(repeating: "g", count: 64)
        )

        await stub.enqueue(remoteTestEventLine("position", data: .object(["position": .number(42.5)])))
        await stub.enqueue(remoteTestEventLine("duration", data: .object(["duration": .number(200)])))
        await stub.enqueue(remoteTestEventLine("playback-state", data: .string("paused")))
        await stub.enqueue(remoteTestEventLine("volume", data: .number(37)))
        await stub.enqueue(remoteTestEventLine("stop-after-current", data: .bool(true)))
        await stub.enqueue(remoteTestEventLine("provider-changed", data: .object(["provider": .string("spotify")])))
        await stub.enqueue(remoteTestEventLine("library-changed", data: .object(["id": .string("PL9")])))
        await stub.enqueue(remoteTestEventLine("queue-changed", data: remoteTestJSON("""
        {
          "items": [{
            "video_id": "yt:1",
            "title": "One",
            "artists": "Artist",
            "album": "Queue Album",
            "queued": false,
            "queued_end": false,
            "autoplay": false,
            "is_video": false,
            "is_upload": false,
            "explicit": false
          }],
          "currentIndex": 0,
          "playedFrom": 0,
          "shuffle": true,
          "repeat": "all",
          "sourceName": "Mix 2"
        }
        """)))
        await stub.enqueue(remoteTestEventLine("queue-index", data: remoteTestJSON("""
        {
          "currentIndex": 0,
          "playedFrom": 0,
          "shuffle": false,
          "repeat": "one",
          "sourceName": null,
          "current": {
            "video_id": "yt:1",
            "title": "Updated",
            "artists": "Artist",
            "album": "Queue Album",
            "queued": false,
            "queued_end": false,
            "autoplay": false,
            "is_video": false,
            "is_upload": false,
            "explicit": false
          }
        }
        """)))
        await stub.enqueue(remoteTestEventLine("now-playing", data: .null))
        await stub.enqueue(remoteTestEventLine("now-playing", data: remoteTestJSON("""
        {
          "videoId": "yt:1",
          "title": "New Now",
          "artists": "Artist",
          "thumbnail": "https://example.com/new.jpg",
          "duration": "4:00",
          "streamClient": "WEB_REMIX"
        }
        """)))

        await waitUntil { controller.nowPlaying?.title == "New Now" }

        XCTAssertEqual(controller.position, 42.5)
        XCTAssertEqual(controller.duration, 200)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.volume, 37)
        XCTAssertTrue(controller.stopAfterCurrent)
        XCTAssertEqual(controller.provider, .spotify)
        XCTAssertEqual(controller.libraryRevision, 1)
        XCTAssertEqual(controller.lastLibraryChangeID, "PL9")
        XCTAssertEqual(controller.queue.count, 1)
        XCTAssertEqual(controller.queue[0].title, "Updated")
        XCTAssertEqual(controller.queueCurrentIndex, 0)
        XCTAssertFalse(controller.shuffle)
        XCTAssertEqual(controller.repeatMode, .one)
        XCTAssertNil(controller.queueSourceName)
        XCTAssertEqual(controller.nowPlaying?.title, "New Now")
        XCTAssertEqual(controller.nowPlaying?.album, "Queue Album")
        XCTAssertEqual(controller.nowPlaying?.duration ?? -1, 240)

        controller.disconnect()
    }

    @MainActor
    func testDisconnectClearsRemoteState() async throws {
        let settings = SettingsStore(db: try AppDatabase.inMemory())
        let stub = StubTransport()
        let controller = try await connectController(
            settings: settings,
            stub: stub,
            token: String(repeating: "h", count: 64)
        )
        XCTAssertNotNil(controller.nowPlaying)
        controller.disconnect()
        XCTAssertEqual(controller.connectionState, .idle)
        XCTAssertNil(controller.nowPlaying)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.position, 0)
        XCTAssertEqual(controller.duration, 0)
        XCTAssertTrue(controller.queue.isEmpty)
        XCTAssertEqual(controller.queueCurrentIndex, -1)
        XCTAssertNil(controller.homeFeed)
        XCTAssertNil(controller.playlistPage)
    }
}
