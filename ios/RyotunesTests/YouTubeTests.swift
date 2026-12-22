import Foundation
import XCTest
@testable import Ryotunes

// MARK: - Stub URLProtocol (YouTube-local copy; SoundCloudTests has its own)

/// URLProtocol stub used to exercise `YouTubeClient` / `YouTubeCipherSolver` /
/// `YouTubeProvider` without touching the network. Named differently from
/// `SoundCloudTests.StubURLProtocol` so both files can coexist in the module.
final class YTStubURLProtocol: URLProtocol {

    struct Stub {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    /// Set by each test; reset in `tearDown()`. Tests run serially.
    static var handler: ((URLRequest) throws -> Stub)?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = YTStubURLProtocol.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let stub = try handler(request)
            let url = request.url ?? URL(string: "https://stub.invalid/")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Test helpers

private final class YTRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var bodies: [Data] = []

    /// Records the request and snapshots its POST body immediately:
    /// URLSession hands URLProtocol a one-shot `httpBodyStream`, so the body
    /// must be read once, here, and reused by handlers and assertions.
    func record(_ request: URLRequest) {
        let data = YTRequestLog.readBody(of: request)
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        bodies.append(data)
    }

    func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requests.count
    }

    func bodyData(at index: Int) -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0, index < bodies.count else { return Data() }
        return bodies[index]
    }

    func bodyObject(at index: Int) -> [String: Any] {
        let data = bodyData(at: index)
        guard !data.isEmpty, let object = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        return object as? [String: Any] ?? [:]
    }

    func lastBodyObject() -> [String: Any] {
        bodyObject(at: count() - 1)
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        requests.removeAll()
        bodies.removeAll()
    }

    func urls() -> [URL] {
        snapshot().compactMap { $0.url }
    }

    private static func readBody(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while true {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

private final class YTCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class YTClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) {
        self.date = date
    }

    var now: Date {
        get {
            lock.lock()
            defer { lock.unlock() }
            return date
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            date = newValue
        }
    }
}

// MARK: - Fixtures

private enum YTFIxture {

    static let playerExcerpt = """
    var HX={rv:function(a){a.reverse()}};
    var AB=function(a){a=a.split("");HX.rv(a);return a.join("")};
    var CD=function(a){return a+"x"};
    var config={signatureTimestamp:20402};
    x.sig||AB(x);
    (b=a.get("n"))&&(b=CD(b));
    """

    static let swjsData = ")]}'\n[[null,null,[7,\"other\",\"CgtFixtureVisitor\"]]]"

    static let searchResponse = """
    {
      "contents": {
        "tabbedSearchResultsRenderer": {
          "tabs": [
            {
              "tabRenderer": {
                "content": {
                  "sectionListRenderer": {
                    "contents": [
                      {
                        "musicShelfRenderer": {
                          "title": {"runs": [{"text": "Songs"}]},
                          "contents": [
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "vid123"},
                                "flexColumns": [
                                  {
                                    "musicResponsiveListItemFlexColumnRenderer": {
                                      "text": {"runs": [{"text": "Midnight Drive"}]}
                                    }
                                  },
                                  {
                                    "musicResponsiveListItemFlexColumnRenderer": {
                                      "text": {"runs": [
                                        {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                                        {"text": " • "},
                                        {"text": "Neon Nights", "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_album1"}}},
                                        {"text": " • "},
                                        {"text": "3:45"}
                                      ]}
                                    }
                                  }
                                ],
                                "thumbnail": {
                                  "musicThumbnailRenderer": {
                                    "thumbnail": {
                                      "thumbnails": [
                                        {"url": "https://yt3.googleusercontent.com/cover1=w60-h60-l90-rj", "width": 60, "height": 60},
                                        {"url": "https://yt3.googleusercontent.com/cover1=w120-h120-l90-rj", "width": 120, "height": 120}
                                      ]
                                    }
                                  }
                                }
                              }
                            },
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "vidvideo"},
                                "flexColumns": [
                                  {
                                    "musicResponsiveListItemFlexColumnRenderer": {
                                      "text": {"runs": [{"text": "Official Video", "navigationEndpoint": {"watchEndpoint": {"videoId": "vidvideo", "musicVideoType": "MUSIC_VIDEO_TYPE_OMV"}}}]}
                                    }
                                  },
                                  {
                                    "musicResponsiveListItemFlexColumnRenderer": {
                                      "text": {"runs": [
                                        {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                                        {"text": " • "},
                                        {"text": "4:00"}
                                      ]}
                                    }
                                  }
                                ],
                                "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://i.ytimg.com/vi/vidvideo/hqdefault.jpg", "width": 480}]}}}
                              }
                            },
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "vidatv"},
                                "flexColumns": [
                                  {
                                    "musicResponsiveListItemFlexColumnRenderer": {
                                      "text": {"runs": [{"text": "Art Track", "navigationEndpoint": {"watchEndpoint": {"videoId": "vidatv", "musicVideoType": "MUSIC_VIDEO_TYPE_ATV"}}}]}
                                    }
                                  },
                                  {
                                    "musicResponsiveListItemFlexColumnRenderer": {
                                      "text": {"runs": [
                                        {"text": "Another Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist2"}}},
                                        {"text": " • "},
                                        {"text": "2:05"}
                                      ]}
                                    }
                                  }
                                ],
                                "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/atv=s120", "width": 120}]}}}
                              }
                            }
                          ],
                          "continuations": [
                            {"nextContinuationData": {"continuation": "TOKEN_1"}}
                          ]
                        }
                      }
                    ]
                  }
                }
              }
            }
          ]
        }
      }
    }
    """

    static let searchMoreResponse = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicResponsiveListItemRenderer": {
                "playlistItemData": {"videoId": "more1"},
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "More Song"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                    {"text": " • "},
                    {"text": "3:00"}
                  ]}}}
                ]
              }
            }
          ]
        }
      }
    }
    """

    static let playlistResponse = """
    {
      "header": {
        "musicEditablePlaylistDetailHeaderRenderer": {
          "header": {
            "musicResponsiveHeaderRenderer": {
              "title": {"runs": [{"text": "Late Night Mix"}]},
              "subtitle": {"runs": [{"text": "Playlist • Neon Artist"}]},
              "thumbnail": {
                "musicThumbnailRenderer": {
                  "thumbnail": {
                    "thumbnails": [
                      {"url": "https://lh3.googleusercontent.com/pl=w120-h120-l90-rj", "width": 120, "height": 120},
                      {"url": "https://lh3.googleusercontent.com/pl=w544-h544-l90-rj", "width": 544, "height": 544}
                    ]
                  }
                }
              }
            }
          }
        }
      },
      "contents": {
        "singleColumnBrowseResultsRenderer": {
          "tabs": [
            {
              "tabRenderer": {
                "content": {
                  "sectionListRenderer": {
                    "contents": [
                      {
                        "musicPlaylistShelfRenderer": {
                          "contents": [
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "p1", "playlistSetVideoId": "set1"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "First Song"}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                                    {"text": " • "},
                                    {"text": "2:30"}
                                  ]}}}
                                ],
                                "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://yt3.googleusercontent.com/p1=w60-h60-l90-rj", "width": 60}]}}}
                              }
                            },
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "p2", "playlistSetVideoId": "to_be_updated_by_client"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Recommended Row"}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "3:00"}]}}}
                                ]
                              }
                            },
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "p3", "playlistSetVideoId": "set2"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Third Song"}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                                    {"text": " • "},
                                    {"text": "4:05"}
                                  ]}}}
                                ]
                              }
                            },
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "p4"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "No Set ID Row"}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "2:00"}]}}}
                                ]
                              }
                            }
                          ]
                        }
                      }
                    ]
                  }
                }
              }
            }
          ]
        }
      }
    }
    """

    static let artistResponse = """
    {
      "header": {
        "musicImmersiveHeaderRenderer": {
          "title": {"runs": [{"text": "Neon Artist"}]},
          "thumbnail": {
            "musicThumbnailRenderer": {
              "thumbnail": {
                "thumbnails": [
                  {"url": "https://yt3.googleusercontent.com/artist=w60-h60-l90-rj", "width": 60},
                  {"url": "https://yt3.googleusercontent.com/artist=w544-h544-l90-rj", "width": 544}
                ]
              }
            }
          }
        }
      },
      "contents": {
        "singleColumnBrowseResultsRenderer": {
          "tabs": [
            {
              "tabRenderer": {
                "content": {
                  "sectionListRenderer": {
                    "contents": [
                      {
                        "musicShelfRenderer": {
                          "title": {"runs": [{"text": "Top songs"}]},
                          "contents": [
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "top1"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Top Hit"}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                                    {"text": " • "},
                                    {"text": "3:10"}
                                  ]}}}
                                ],
                                "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://yt3.googleusercontent.com/top1=w120-h120-l90-rj", "width": 120}]}}}
                              }
                            },
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "topv"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Top Video", "navigationEndpoint": {"watchEndpoint": {"videoId": "topv", "musicVideoType": "MUSIC_VIDEO_TYPE_OMV"}}}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "3:20"}]}}}
                                ]
                              }
                            }
                          ]
                        }
                      },
                      {
                        "musicCarouselShelfRenderer": {
                          "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Albums"}]}}},
                          "contents": [
                            {
                              "musicTwoRowItemRenderer": {
                                "title": {"runs": [{"text": "Neon Nights"}]},
                                "subtitle": {"runs": [{"text": "Album • 2020"}]},
                                "thumbnailRenderer": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [
                                  {"url": "https://lh3.googleusercontent.com/alb=w120-h120-l90-rj", "width": 120},
                                  {"url": "https://lh3.googleusercontent.com/alb=w544-h544-l90-rj", "width": 544}
                                ]}}},
                                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_album1"}}
                              }
                            },
                            {
                              "musicTwoRowItemRenderer": {
                                "title": {"runs": [{"text": "Neon Single"}]},
                                "subtitle": {"runs": [{"text": "Single • 2021"}]},
                                "thumbnailRenderer": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/single=w120-h120-l90-rj", "width": 120}]}}},
                                "navigationEndpoint": {"browseEndpoint": {"browseId": "VLOLAK5uy_single"}}
                              }
                            }
                          ]
                        }
                      },
                      {
                        "musicCarouselShelfRenderer": {
                          "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Singles & EPs"}]}}},
                          "contents": [
                            {
                              "musicTwoRowItemRenderer": {
                                "title": {"runs": [{"text": "Neon EP"}]},
                                "subtitle": {"runs": [{"text": "EP • 2022"}]},
                                "thumbnailRenderer": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/ep=w120-h120-l90-rj", "width": 120}]}}},
                                "navigationEndpoint": {"browseEndpoint": {"browseId": "VLOLAK5uy_ep"}}
                              }
                            }
                          ]
                        }
                      },
                      {
                        "musicCarouselShelfRenderer": {
                          "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Playlists"}]}}},
                          "contents": [
                            {
                              "musicTwoRowItemRenderer": {
                                "title": {"runs": [{"text": "Neon Mix"}]},
                                "subtitle": {"runs": [{"text": "Playlist"}]},
                                "thumbnailRenderer": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/mix=w120-h120-l90-rj", "width": 120}]}}},
                                "navigationEndpoint": {"browseEndpoint": {"browseId": "VLPLmix"}}
                              }
                            }
                          ]
                        }
                      }
                    ]
                  }
                }
              }
            }
          ]
        }
      }
    }
    """

    static let homeResponse = """
    {
      "contents": {
        "singleColumnBrowseResultsRenderer": {
          "tabs": [
            {
              "tabRenderer": {
                "content": {
                  "sectionListRenderer": {
                    "contents": [
                      {
                        "musicCarouselShelfRenderer": {
                          "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Quick picks"}]}}},
                          "contents": [
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "home1"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Home Song"}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                                    {"text": " • "},
                                    {"text": "3:00"}
                                  ]}}}
                                ],
                                "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://yt3.googleusercontent.com/home1=w120-h120-l90-rj", "width": 120}]}}}
                              }
                            },
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "homev"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Home Video", "navigationEndpoint": {"watchEndpoint": {"videoId": "homev", "musicVideoType": "MUSIC_VIDEO_TYPE_OMV"}}}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "4:00"}]}}}
                                ]
                              }
                            }
                          ]
                        }
                      },
                      {
                        "musicCarouselShelfRenderer": {
                          "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Recommended albums"}]}}},
                          "contents": [
                            {
                              "musicTwoRowItemRenderer": {
                                "title": {"runs": [{"text": "Neon Nights"}]},
                                "subtitle": {"runs": [{"text": "Album • Neon Artist"}]},
                                "thumbnailRenderer": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/alb=w120-h120-l90-rj", "width": 120}]}}},
                                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_album1"}}
                              }
                            }
                          ]
                        }
                      },
                      {
                        "musicCarouselShelfRenderer": {
                          "header": {"musicCarouselShelfBasicHeaderRenderer": {"title": {"runs": [{"text": "Videos only"}]}}},
                          "contents": [
                            {
                              "musicTwoRowItemRenderer": {
                                "title": {"runs": [{"text": "A Video"}]},
                                "subtitle": {"runs": [{"text": "Video"}]},
                                "navigationEndpoint": {"watchEndpoint": {"videoId": "vidonly", "musicVideoType": "MUSIC_VIDEO_TYPE_OMV"}}
                              }
                            }
                          ]
                        }
                      }
                    ]
                  }
                }
              }
            }
          ]
        }
      }
    }
    """

    static let nextResponse = """
    {
      "contents": {
        "playlistPanelRenderer": {
          "contents": [
            {
              "playlistPanelVideoRenderer": {
                "videoId": "seed",
                "title": {"runs": [{"text": "Seed Song"}]},
                "longBylineText": {"runs": [{"text": "Seed Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCseed"}}}]},
                "lengthText": {"runs": [{"text": "3:00"}]}
              }
            },
            {
              "playlistPanelVideoRenderer": {
                "videoId": "rel1",
                "title": {"runs": [{"text": "Related One"}]},
                "longBylineText": {"runs": [
                  {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                  {"text": " • "},
                  {"text": "Neon Nights"}
                ]},
                "thumbnail": {"thumbnails": [
                  {"url": "https://i.ytimg.com/vi/rel1/hqdefault.jpg?sqp=abc", "width": 480, "height": 360},
                  {"url": "https://i.ytimg.com/vi/rel1/maxresdefault.jpg", "width": 1280, "height": 720}
                ]},
                "lengthText": {"runs": [{"text": "4:05"}]}
              }
            },
            {
              "playlistPanelVideoRenderer": {
                "videoId": "relvideo",
                "title": {"runs": [{"text": "Related Video"}]},
                "navigationEndpoint": {"watchEndpoint": {"videoId": "relvideo", "musicVideoType": "MUSIC_VIDEO_TYPE_OMV"}},
                "lengthText": {"runs": [{"text": "5:00"}]}
              }
            }
          ]
        }
      }
    }
    """

    static let playerMetadataResponse = """
    {
      "playabilityStatus": {"status": "OK"},
      "videoDetails": {
        "videoId": "vid123",
        "title": "Midnight Drive",
        "author": "Neon Artist",
        "lengthSeconds": "225",
        "thumbnail": {
          "thumbnails": [
            {"url": "https://i.ytimg.com/vi/vid123/hqdefault.jpg?sqp=abc", "width": 480, "height": 360},
            {"url": "https://i.ytimg.com/vi/vid123/maxresdefault.jpg", "width": 1280, "height": 720}
          ]
        }
      }
    }
    """
}

// MARK: - Tests

final class YouTubeTests: XCTestCase {

    override func tearDown() {
        YTStubURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeSettings() throws -> SettingsStore {
        let db = try AppDatabase.inMemory()
        return SettingsStore(db: db)
    }

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YTStubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }

    private func stub(
        status: Int = 200,
        body: String,
        headers: [String: String] = [:],
        contentType: String = "application/json"
    ) -> YTStubURLProtocol.Stub {
        var merged = headers
        if merged["Content-Type"] == nil {
            merged["Content-Type"] = contentType
        }
        return YTStubURLProtocol.Stub(status: status, headers: merged, body: Data(body.utf8))
    }

    private func parseJSON(_ text: String) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    private func seedVisitor(_ settings: SettingsStore, _ value: String = "CgtSeededVisitor") throws {
        try settings.set(value, for: "youtube_visitor_data")
    }

    private func queryItems(of url: URL?) -> [String: String] {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [:]
        }
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    private func clientContext(_ body: [String: Any]) -> [String: Any] {
        let context = body["context"] as? [String: Any]
        return context?["client"] as? [String: Any] ?? [:]
    }

    private func expectProviderError(
        _ expected: ProviderError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected) but succeeded", file: file, line: line)
        } catch let error as ProviderError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("expected \(expected) but got \(error)", file: file, line: line)
        }
    }

    /// Writes the synthetic player excerpt into a temporary cipher cache so
    /// `YouTubeCipherSolver` loads it from disk without network.
    private func makeCipher(
        session: URLSession,
        js: String = YTFIxture.playerExcerpt,
        hash: String = "testhash"
    ) throws -> YouTubeCipherSolver {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-cipher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data((hash + "\n").utf8).write(to: directory.appendingPathComponent("current_hash.txt"))
        let jsURL = directory.appendingPathComponent("player_\(hash).js")
        try Data(js.utf8).write(to: jsURL)
        let fixedNow = Date()
        try FileManager.default.setAttributes([.modificationDate: fixedNow], ofItemAtPath: jsURL.path)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return YouTubeCipherSolver(session: session, cacheDirectory: directory, now: { fixedNow })
    }

    private func makeProvider(
        settings: SettingsStore,
        session: URLSession,
        cipher: YouTubeCipherSolver? = nil,
        retryDelays: [TimeInterval] = []
    ) throws -> YouTubeProvider {
        let client = YouTubeClient(settings: settings, session: session, retryDelays: retryDelays)
        let solver = try cipher ?? makeCipher(session: session)
        return YouTubeProvider(client: client, cipher: solver, playlistRetryDelays: [0, 0, 0])
    }

    // MARK: - Parser: search

    func testSearchPageParsingMapsSongsAndFiltersVideos() throws {
        let root = try parseJSON(YTFIxture.searchResponse)
        let page = YouTubeParser.searchPage(from: root)

        XCTAssertEqual(page.next, "TOKEN_1")
        // vidvideo (MUSIC_VIDEO_TYPE_OMV) is filtered out; vidatv (ATV) stays.
        XCTAssertEqual(page.tracks.map { $0.id }, ["vid123", "vidatv"])

        let first = page.tracks[0]
        XCTAssertEqual(first.title, "Midnight Drive")
        XCTAssertEqual(first.artists, ["Neon Artist"])
        XCTAssertEqual(first.artistID, "UCartist1")
        XCTAssertEqual(first.album, "Neon Nights")
        XCTAssertEqual(first.albumID, "MPREb_album1")
        XCTAssertEqual(first.duration, 225, accuracy: 0.0001)
        XCTAssertEqual(first.thumbnailURL, "https://yt3.googleusercontent.com/cover1=w544-h544-l90-rj")
        XCTAssertEqual(first.source, .youtube)
        XCTAssertEqual(first.rating, .none)

        let second = page.tracks[1]
        XCTAssertEqual(second.title, "Art Track")
        XCTAssertEqual(second.artists, ["Another Artist"])
        XCTAssertEqual(second.artistID, "UCartist2")
        XCTAssertEqual(second.album, "")
        XCTAssertNil(second.albumID)
        XCTAssertEqual(second.duration, 125, accuracy: 0.0001)
        XCTAssertEqual(second.thumbnailURL, "https://lh3.googleusercontent.com/atv=w544-h544-l90-rj")
        XCTAssertEqual(second.source, .youtube)
    }

    // MARK: - Parser: playlist

    func testPlaylistPageParsingHeaderSentinelAndBlankDetection() throws {
        let root = try parseJSON(YTFIxture.playlistResponse)
        let page = try XCTUnwrap(YouTubeParser.playlistPage(from: root, id: "VLPLmix"))

        XCTAssertEqual(page.id, "VLPLmix")
        XCTAssertEqual(page.title, "Late Night Mix")
        XCTAssertEqual(page.subtitle, "Playlist • Neon Artist")
        XCTAssertEqual(page.thumbnailURL?.absoluteString, "https://lh3.googleusercontent.com/pl=w544-h544-l90-rj")
        // p2 is the recommendation sentinel; p4 has no setVideoId in a
        // playlist-shaped page, so both are dropped.
        XCTAssertEqual(page.tracks.map { $0.id }, ["p1", "p3"])
        XCTAssertEqual(page.tracks[0].title, "First Song")
        XCTAssertEqual(page.tracks[0].duration, 150, accuracy: 0.0001)
        XCTAssertEqual(page.tracks[0].thumbnailURL, "https://yt3.googleusercontent.com/p1=w544-h544-l90-rj")
        XCTAssertEqual(page.tracks[1].title, "Third Song")
        XCTAssertEqual(page.tracks[1].duration, 245, accuracy: 0.0001)
        XCTAssertNil(page.tracks[1].thumbnailURL)
        XCTAssertEqual(page.tracks[1].artists, ["Neon Artist"])

        // A blank page (no header, no cover, no rows, no continuation) is
        // rejected so the provider retries.
        XCTAssertNil(YouTubeParser.playlistPage(from: [:], id: "VLPLmix"))
        XCTAssertNil(YouTubeParser.playlistPage(from: ["contents": [String: Any]()], id: "VLPLmix"))
        // A page with a title but no rows is a real (empty) playlist.
        let titled = try parseJSON(#"{"header": {"musicResponsiveHeaderRenderer": {"title": {"runs": [{"text": "Empty Mix"}]}}}}"#)
        let emptyPage = try XCTUnwrap(YouTubeParser.playlistPage(from: titled, id: "VLPLempty"))
        XCTAssertEqual(emptyPage.title, "Empty Mix")
        XCTAssertTrue(emptyPage.tracks.isEmpty)
    }

    func testPlaylistPageAlbumHeaderFillsRowsAndNormalization() throws {
        XCTAssertEqual(YouTubeParser.normalizePlaylistID("VLPLmix"), "VLPLmix")
        XCTAssertEqual(YouTubeParser.normalizePlaylistID("PLmix"), "VLPLmix")
        XCTAssertEqual(YouTubeParser.normalizePlaylistID("OLAK5uy_abc"), "VLOLAK5uy_abc")
        XCTAssertEqual(YouTubeParser.normalizePlaylistID("MPREb_album1"), "MPREb_album1")
        XCTAssertEqual(YouTubeParser.normalizePlaylistID("  PLmix  "), "VLPLmix")

        let root = try parseJSON(YTFIxture.playlistResponse)
        let page = try XCTUnwrap(YouTubeParser.playlistPage(from: root, id: "MPREb_album1"))
        XCTAssertEqual(page.id, "MPREb_album1")
        // Album rows without an album name get the header title.
        XCTAssertEqual(page.tracks.map { $0.album }, ["Late Night Mix", "Late Night Mix"])

        // OLAK album ids are normalized to VLOLAK…; the album header still
        // applies with the VL prefix present (and without it).
        XCTAssertTrue(YouTubeParser.isAlbumBrowseID("MPREb_album1"))
        XCTAssertTrue(YouTubeParser.isAlbumBrowseID("VLOLAK5uy_abc"))
        XCTAssertTrue(YouTubeParser.isAlbumBrowseID("OLAK5uy_abc"))
        XCTAssertFalse(YouTubeParser.isAlbumBrowseID("VLPLmix"))
        XCTAssertFalse(YouTubeParser.isAlbumBrowseID("PLmix"))

        let normalizedOLAK = YouTubeParser.normalizePlaylistID("OLAK5uy_abc")
        XCTAssertEqual(normalizedOLAK, "VLOLAK5uy_abc")
        let olakPage = try XCTUnwrap(YouTubeParser.playlistPage(from: root, id: normalizedOLAK))
        XCTAssertEqual(olakPage.id, "VLOLAK5uy_abc")
        XCTAssertEqual(olakPage.title, "Late Night Mix")
        XCTAssertEqual(olakPage.tracks.map { $0.album }, ["Late Night Mix", "Late Night Mix"])
        XCTAssertEqual(olakPage.tracks[0].thumbnailURL, "https://yt3.googleusercontent.com/p1=w544-h544-l90-rj")
        XCTAssertEqual(olakPage.tracks[1].thumbnailURL, "https://lh3.googleusercontent.com/pl=w544-h544-l90-rj")
        XCTAssertEqual(olakPage.tracks.map { $0.artists }, [["Neon Artist"], ["Neon Artist"]])

        let bareOLAKPage = try XCTUnwrap(YouTubeParser.playlistPage(from: root, id: "OLAK5uy_abc"))
        XCTAssertEqual(bareOLAKPage.tracks.map { $0.album }, ["Late Night Mix", "Late Night Mix"])

        // A plain playlist id does not get the album header fill.
        let playlistPage = try XCTUnwrap(YouTubeParser.playlistPage(from: root, id: "VLPLmix"))
        XCTAssertEqual(playlistPage.tracks.map { $0.album }, ["", ""])
    }

    // MARK: - Parser: artist

    func testArtistPageParsingTopTracksAndShelves() throws {
        let root = try parseJSON(YTFIxture.artistResponse)
        let page = YouTubeParser.artistPage(from: root, id: "UCartist1")

        XCTAssertEqual(page.id, "UCartist1")
        XCTAssertEqual(page.name, "Neon Artist")
        XCTAssertEqual(page.thumbnailURL?.absoluteString, "https://yt3.googleusercontent.com/artist=w544-h544-l90-rj")

        // Top video row (OMV) filtered out.
        XCTAssertEqual(page.topTracks.map { $0.id }, ["top1"])
        XCTAssertEqual(page.topTracks.first?.title, "Top Hit")
        XCTAssertEqual(page.topTracks.first?.artists ?? [], ["Neon Artist"])
        XCTAssertEqual(try XCTUnwrap(page.topTracks.first).duration, 190, accuracy: 0.0001)

        XCTAssertEqual(page.albums.map { $0.id }, ["MPREb_album1", "VLOLAK5uy_single", "VLOLAK5uy_ep"])
        XCTAssertEqual(page.albums.map { $0.kind }, [.album, .playlist, .playlist])
        XCTAssertEqual(page.albums.first?.title, "Neon Nights")
        XCTAssertEqual(page.albums.first?.subtitle, "Album • 2020")
        XCTAssertEqual(page.albums.first?.thumbnailURL?.absoluteString, "https://lh3.googleusercontent.com/alb=w544-h544-l90-rj")
        XCTAssertEqual(page.albums.first?.provider, .youtube)

        XCTAssertEqual(page.playlists.map { $0.id }, ["VLPLmix"])
        XCTAssertEqual(page.playlists.first?.kind, .playlist)
        XCTAssertEqual(page.playlists.first?.title, "Neon Mix")
        XCTAssertEqual(page.playlists.first?.subtitle, "Playlist")
    }

    // MARK: - Parser: home

    func testHomeShelvesParsingFiltersVideosAndDropsEmptyShelves() throws {
        let root = try parseJSON(YTFIxture.homeResponse)
        let shelves = YouTubeParser.homeShelves(from: root)

        XCTAssertEqual(shelves.map { $0.id }, ["youtube:shelf:0", "youtube:shelf:1"])
        XCTAssertEqual(shelves.map { $0.title }, ["Quick picks", "Recommended albums"])

        let quick = shelves[0]
        XCTAssertEqual(quick.items.map { $0.id }, ["home1"])
        XCTAssertEqual(quick.items[0].kind, .song)
        XCTAssertEqual(quick.items[0].title, "Home Song")
        XCTAssertEqual(quick.items[0].subtitle, "Neon Artist • 3:00")
        XCTAssertEqual(quick.items[0].thumbnailURL?.absoluteString, "https://yt3.googleusercontent.com/home1=w544-h544-l90-rj")
        XCTAssertEqual(quick.items[0].provider, .youtube)

        let albums = shelves[1]
        XCTAssertEqual(albums.items.map { $0.id }, ["MPREb_album1"])
        XCTAssertEqual(albums.items[0].kind, .album)
        XCTAssertEqual(albums.items[0].title, "Neon Nights")
        XCTAssertEqual(albums.items[0].subtitle, "Album • Neon Artist")
        XCTAssertEqual(albums.items[0].thumbnailURL?.absoluteString, "https://lh3.googleusercontent.com/alb=w544-h544-l90-rj")
    }

    // MARK: - Parser: next / related

    func testNextRelatedParsingAndBylineArtist() throws {
        let root = try parseJSON(YTFIxture.nextResponse)
        let tracks = YouTubeParser.tracks(from: root)

        // relvideo is an OMV row and is filtered out.
        XCTAssertEqual(tracks.map { $0.id }, ["seed", "rel1"])

        let related = tracks[1]
        XCTAssertEqual(related.title, "Related One")
        XCTAssertEqual(related.artists, ["Neon Artist"])
        XCTAssertEqual(related.artistID, "UCartist1")
        XCTAssertEqual(related.duration, 245, accuracy: 0.0001)
        XCTAssertEqual(related.thumbnailURL, "https://i.ytimg.com/vi/rel1/maxresdefault.jpg")
        XCTAssertEqual(related.source, .youtube)

        // playlistPanelVideoRenderer without a byline still parses title and
        // duration.
        XCTAssertEqual(tracks[0].title, "Seed Song")
        XCTAssertEqual(tracks[0].artists, ["Seed Artist"])
        XCTAssertEqual(tracks[0].artistID, "UCseed")
    }

    // MARK: - Helpers: duration / thumbnail / format / URL

    func testDurationParsingAndThumbnailUpgrade() {
        XCTAssertTrue(YouTubeDuration.isDuration("3:45"))
        XCTAssertTrue(YouTubeDuration.isDuration("12:05"))
        XCTAssertTrue(YouTubeDuration.isDuration("1:02:03"))
        XCTAssertFalse(YouTubeDuration.isDuration("abc"))
        XCTAssertFalse(YouTubeDuration.isDuration("3:7"))
        XCTAssertFalse(YouTubeDuration.isDuration(""))

        XCTAssertEqual(YouTubeDuration.seconds("3:45"), 225)
        XCTAssertEqual(YouTubeDuration.seconds("0:07"), 7)
        XCTAssertEqual(YouTubeDuration.seconds("1:02:03"), 3723)
        XCTAssertNil(YouTubeDuration.seconds("nope"))

        XCTAssertEqual(
            YouTubeArt.upgrade("https://yt3.googleusercontent.com/abc=w60-h60-l90-rj"),
            "https://yt3.googleusercontent.com/abc=w544-h544-l90-rj"
        )
        XCTAssertEqual(
            YouTubeArt.upgrade("https://lh3.googleusercontent.com/abc=s120-c"),
            "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj"
        )
        XCTAssertEqual(
            YouTubeArt.upgrade("https://yt3.googleusercontent.com/abc"),
            "https://yt3.googleusercontent.com/abc=w544-h544-l90-rj"
        )
        XCTAssertEqual(
            YouTubeArt.upgrade("https://i.ytimg.com/vi/xyz/hqdefault.jpg"),
            "https://i.ytimg.com/vi/xyz/hqdefault.jpg"
        )
        XCTAssertEqual(
            YouTubeArt.upgrade("https://i.ytimg.com/vi/xyz/hqdefault.jpg?sqp=abc"),
            "https://i.ytimg.com/vi/xyz/hqdefault.jpg?sqp=abc"
        )
        XCTAssertNil(YouTubeArt.upgrade(nil))
        XCTAssertNil(YouTubeArt.upgrade("   "))
    }

    private func format(
        itag: Int,
        mime: String,
        bitrate: Int = 0,
        quality: String = "",
        channels: Int = 2,
        url: String = "https://example.invalid/audio"
    ) -> YTPlayerFormat {
        YTPlayerFormat(
            itag: itag,
            url: url,
            mimeType: mime,
            bitrate: bitrate,
            audioQuality: quality,
            audioChannels: channels
        )
    }

    func testFormatSelectionPrefersMP4AOverOpusAndQuality() {
        let opus251 = format(itag: 251, mime: #"audio/webm; codecs="opus""#, bitrate: 130000, quality: "AUDIO_QUALITY_MEDIUM")
        let opus250 = format(itag: 250, mime: #"audio/webm; codecs="opus""#, bitrate: 70000, quality: "AUDIO_QUALITY_LOW")
        let aac141 = format(itag: 141, mime: #"audio/mp4; codecs="mp4a.40.2""#, bitrate: 256000, quality: "AUDIO_QUALITY_HIGH")
        let aac140 = format(itag: 140, mime: #"audio/mp4; codecs="mp4a.40.2""#, bitrate: 128000, quality: "AUDIO_QUALITY_MEDIUM")
        let aac139 = format(itag: 139, mime: #"audio/mp4; codecs="mp4a.40.5""#, bitrate: 48000, quality: "AUDIO_QUALITY_LOW")

        // mp4a 141 beats opus and lower AAC itags regardless of order.
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([opus251, aac139, aac140, aac141])?.itag, 141)
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([aac141, opus251, aac140])?.itag, 141)
        // AAC 140 is chosen over opus 251 when 141 is absent.
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([opus251, aac140, opus250])?.itag, 140)
        // 140 > 139.
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([aac139, aac140])?.itag, 140)
        // Opus/webm only: nothing playable (caller falls back to HLS).
        XCTAssertNil(YTFormatSelector.chooseAudioFormat([opus251, opus250]))
        XCTAssertNil(YTFormatSelector.chooseAudioFormat([]))

        // Same itag: HIGH beats LOW, then higher bitrate wins.
        let lowQuality140 = format(itag: 140, mime: "audio/mp4", bitrate: 96000, quality: "AUDIO_QUALITY_LOW")
        let highQuality140 = format(itag: 140, mime: "audio/mp4", bitrate: 128000, quality: "AUDIO_QUALITY_HIGH")
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([lowQuality140, highQuality140])?.audioQuality, "AUDIO_QUALITY_HIGH")
        let slow140 = format(itag: 140, mime: "audio/mp4", bitrate: 64000, quality: "AUDIO_QUALITY_MEDIUM")
        let fast140 = format(itag: 140, mime: "audio/mp4", bitrate: 128000, quality: "AUDIO_QUALITY_MEDIUM")
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([slow140, fast140])?.bitrate, 128000)

        // Unknown AAC itag ranks below 139; video formats are ignored.
        let unknownAAC = format(itag: 234, mime: "audio/mp4", bitrate: 128000, quality: "AUDIO_QUALITY_HIGH")
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([unknownAAC, aac139])?.itag, 139)
        let video = format(itag: 137, mime: "video/mp4", bitrate: 4000000, quality: "", channels: 0)
        XCTAssertNil(YTFormatSelector.chooseAudioFormat([video]))
        // audioChannels > 0 counts as audio even without an audio/ mime.
        let oddAAC = format(itag: 140, mime: "application/mp4", bitrate: 128000, quality: "AUDIO_QUALITY_MEDIUM", channels: 2)
        XCTAssertEqual(YTFormatSelector.chooseAudioFormat([oddAAC])?.itag, 140)
    }

    func testStreamURLQueryHelpersAndExpiry() {
        let cipher = "s=abcdef&sp=sig&url=https%3A%2F%2Frr1.googlevideo.com%2Fvideoplayback%3Fitag%3D140%26expire%3D1766400000"
        let parsed = YTStreamURL.parseQuery(cipher)
        XCTAssertEqual(parsed["s"], "abcdef")
        XCTAssertEqual(parsed["sp"], "sig")
        XCTAssertEqual(parsed["url"], "https://rr1.googlevideo.com/videoplayback?itag=140&expire=1766400000")

        let signed = YTStreamURL.setQueryValue(
            "https://rr1.googlevideo.com/videoplayback?itag=140&expire=1766400000",
            key: "sig",
            value: "a+b/c="
        )
        let signedURL = signed.flatMap { URL(string: $0) }
        XCTAssertNotNil(signedURL)
        XCTAssertEqual(queryItems(of: signedURL)["sig"], "a+b/c=")
        XCTAssertEqual(queryItems(of: signedURL)["itag"], "140")
        XCTAssertEqual(queryItems(of: signedURL)["expire"], "1766400000")
        XCTAssertTrue(signed?.contains("sig=a%2Bb%2Fc%3D") == true)

        // Replacing an existing parameter does not duplicate it.
        let replaced = YTStreamURL.setQueryValue("https://x.invalid/a?n=old&keep=1", key: "n", value: "new")
        let replacedURL = replaced.flatMap { URL(string: $0) }
        XCTAssertNotNil(replacedURL)
        XCTAssertEqual(queryItems(of: replacedURL)["n"], "new")
        XCTAssertEqual(queryItems(of: replacedURL)["keep"], "1")
        XCTAssertEqual(replacedURL?.absoluteString.components(separatedBy: "n=").count, 2)

        XCTAssertEqual(YTStreamURL.queryValue("https://x.invalid/a?n=abc&expire=5", name: "n"), "abc")
        XCTAssertNil(YTStreamURL.queryValue("https://x.invalid/a", name: "n"))

        let expiry = YTStreamURL.expiry(fromURLString: "https://rr1.googlevideo.com/videoplayback?expire=1766400000")
        XCTAssertEqual(expiry, Date(timeIntervalSince1970: 1766400000))
        XCTAssertNil(YTStreamURL.expiry(fromURLString: "https://rr1.googlevideo.com/videoplayback?expire=0"))
        XCTAssertNil(YTStreamURL.expiry(fromURLString: "https://rr1.googlevideo.com/videoplayback?expire=abc"))
        XCTAssertNil(YTStreamURL.expiry(fromURLString: "https://rr1.googlevideo.com/videoplayback"))
        XCTAssertEqual(
            YTStreamURL.expiry(from: URL(string: "https://x.invalid/a?expire=123")!),
            Date(timeIntervalSince1970: 123)
        )
    }

    // MARK: - Playability / visitor data

    func testBotGateDetectionStraightensApostrophes() {
        XCTAssertTrue(YouTubeParser.isBotGate(status: "LOGIN_REQUIRED", reason: "Sign in to confirm you\u{2019}re not a bot"))
        XCTAssertTrue(YouTubeParser.isBotGate(status: "LOGIN_REQUIRED", reason: "Sign in to confirm you're not a bot"))
        XCTAssertTrue(YouTubeParser.isBotGate(status: "LOGIN_REQUIRED", reason: "Please sign in; not a bot"))
        XCTAssertFalse(YouTubeParser.isBotGate(status: "LOGIN_REQUIRED", reason: "Sign in to confirm your age"))
        XCTAssertFalse(YouTubeParser.isBotGate(status: "OK", reason: "not a bot"))
        XCTAssertFalse(YouTubeParser.isBotGate(status: "ERROR", reason: "not a bot"))

        let root = try? parseJSON(#"{"playabilityStatus": {"status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"}}"#)
        let playability = YouTubeParser.playabilityStatus(from: root ?? [:])
        XCTAssertEqual(playability.status, "LOGIN_REQUIRED")
        XCTAssertEqual(playability.reason, "Sign in to confirm you're not a bot")
        XCTAssertTrue(YouTubeParser.isBotGate(status: playability.status, reason: playability.reason))
    }

    func testVisitorDataExtraction() {
        XCTAssertEqual(
            YouTubeClient.parseVisitorData(Data(YTFIxture.swjsData.utf8)),
            "CgtFixtureVisitor"
        )
        XCTAssertEqual(
            YouTubeClient.parseVisitorData(Data(")]}'\n[[null,null,[7,\"other\",\"CgsSecondForm\"]]]".utf8)),
            "CgsSecondForm"
        )
        XCTAssertEqual(
            YouTubeClient.parseVisitorData(Data("[[null,null,[1,\"x\",\"not-a-visitor\",\"CgtLater\"]]]".utf8)),
            "CgtLater"
        )
        XCTAssertNil(YouTubeClient.parseVisitorData(Data(")]}'\n[[null,null,[7,\"other\",\"Other\"]]]".utf8)))
        XCTAssertNil(YouTubeClient.parseVisitorData(Data(")]}'\n[[null,null]]".utf8)))
        XCTAssertNil(YouTubeClient.parseVisitorData(Data("garbage".utf8)))
        XCTAssertNil(YouTubeClient.parseVisitorData(Data()))
    }

    // MARK: - Cipher

    func testCipherAnalysisSourceAssemblyAndEvaluation() async throws {
        let analysis = YouTubeCipherSolver.analyze(js: YTFIxture.playerExcerpt)
        XCTAssertEqual(analysis.sts, 20402)
        XCTAssertEqual(analysis.sigName, "AB")
        XCTAssertEqual(analysis.nName, "CD")

        let sigSource = try XCTUnwrap(analysis.sigSource)
        XCTAssertTrue(sigSource.contains("var HX={rv:function(a){a.reverse()}};"))
        XCTAssertTrue(sigSource.contains("var AB=function(a)"))
        XCTAssertTrue(sigSource.hasSuffix("var _sig=AB;"))

        let nSource = try XCTUnwrap(analysis.nSource)
        XCTAssertTrue(nSource.contains("var CD=function(a)"))
        XCTAssertTrue(nSource.hasSuffix("var _n=CD;"))
        XCTAssertFalse(nSource.contains("HX"))

        XCTAssertEqual(
            YouTubeCipherSolver.evaluate(source: sigSource, functionName: "_sig", input: "abcdef"),
            "fedcba"
        )
        XCTAssertEqual(
            YouTubeCipherSolver.evaluate(source: nSource, functionName: "_n", input: "abc"),
            "abcx"
        )

        let solver = YouTubeCipherSolver(
            session: makeStubbedSession(),
            cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("yt-unused-\(UUID().uuidString)")
        )
        let adopted = await solver.adoptPlayerJS(YTFIxture.playerExcerpt)
        XCTAssertEqual(adopted, analysis)
        let sts = try await solver.signatureTimestamp()
        XCTAssertEqual(sts, 20402)
        let sig = try await solver.solveSignature("abcdef")
        XCTAssertEqual(sig, "fedcba")
        let n = try await solver.transformN("abc")
        XCTAssertEqual(n, "abcx")
    }

    func testCipherExtractDeclarationIgnoresBracesInStrings() {
        let js = #"var Q=function(a){if(a){return "}"}return {b:1}};var R=1;"#
        let declaration = YouTubeCipherSolver.extractDeclaration(js: js, name: "Q")
        XCTAssertEqual(declaration, #"var Q=function(a){if(a){return "}"}return {b:1}}"#)
        XCTAssertNil(YouTubeCipherSolver.extractDeclaration(js: js, name: "Missing"))
        XCTAssertNil(YouTubeCipherSolver.transformSource(js: js, name: "Missing", export: "_sig"))

        XCTAssertEqual(
            YouTubeCipherSolver.extractPlayerHash(fromIframe: #"x='player\/HASH_123-abc\/';"#),
            "HASH_123-abc"
        )
        XCTAssertEqual(
            YouTubeCipherSolver.extractPlayerHash(fromIframe: "url=/s/player/hash2/player_ias.js"),
            "hash2"
        )
        XCTAssertNil(YouTubeCipherSolver.extractPlayerHash(fromIframe: "no hash"))
        XCTAssertTrue(YouTubeCipherSolver.isValidPlayerHash("abc_DEF-123"))
        XCTAssertFalse(YouTubeCipherSolver.isValidPlayerHash("bad hash"))
        XCTAssertFalse(YouTubeCipherSolver.isValidPlayerHash(""))

        XCTAssertEqual(YouTubeCipherSolver.extractSignatureTimestamp(fromJS: "a.signatureTimestamp=20402;"), 20402)
        XCTAssertEqual(YouTubeCipherSolver.extractSignatureTimestamp(fromJS: #"{"sts":12345}"#), 12345)
        XCTAssertNil(YouTubeCipherSolver.extractSignatureTimestamp(fromJS: "nothing"))

        XCTAssertNil(YouTubeCipherSolver.evaluate(source: "var _sig=function(a){return a};", functionName: "_missing", input: "x"))
        XCTAssertNil(YouTubeCipherSolver.evaluate(source: "var _sig=function(a){", functionName: "_sig", input: "x"))
    }

    func testCipherEvaluateWithTimeoutBoundsBadBundles() {
        // A normal script evaluates through the timed wrapper.
        let source = "var _sig=function(a){return a.split('').reverse().join('')};"
        XCTAssertEqual(
            YouTubeCipherSolver.evaluateWithTimeout(source: source, functionName: "_sig", input: "abc", timeout: 1),
            "cba"
        )
        // Missing exports / syntax errors still return nil promptly.
        XCTAssertNil(
            YouTubeCipherSolver.evaluateWithTimeout(source: "var x=1;", functionName: "_sig", input: "abc", timeout: 1)
        )
        XCTAssertNil(
            YouTubeCipherSolver.evaluateWithTimeout(source: "var _sig=function(a){", functionName: "_sig", input: "abc", timeout: 1)
        )
        // A script that does not return in time is abandoned (nil) instead of
        // wedging the solver; the worker finishes its ~0.6 s wait on its own.
        let timedOut = YouTubeCipherSolver.evaluateWithTimeout(
            source: "var _sig=function(a){var t=Date.now();while(Date.now()-t<600){}return a;};",
            functionName: "_sig",
            input: "abc",
            timeout: 0.05
        )
        XCTAssertNil(timedOut)
    }

    func testCipherFetchesCachesAndReloadsPlayerJS() async throws {
        let log = YTRequestLog()
        let iframe = #"var x='player\/abcHASH123\/';"#
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "") }
            if url.host == "www.youtube.com", url.path == "/iframe_api" {
                return self.stub(body: iframe, contentType: "application/javascript")
            }
            if url.host == "www.youtube.com", url.path == "/s/player/abcHASH123/player_ias.vflset/en_GB/base.js" {
                return self.stub(body: YTFIxture.playerExcerpt, contentType: "application/javascript")
            }
            return self.stub(status: 404, body: "")
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-cipher-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        let solver = YouTubeCipherSolver(session: makeStubbedSession(), cacheDirectory: directory)
        let sts = try await solver.signatureTimestamp()
        XCTAssertEqual(sts, 20402)
        let sig = try await solver.solveSignature("abcdef")
        XCTAssertEqual(sig, "fedcba")
        let n = try await solver.transformN("abc")
        XCTAssertEqual(n, "abcx")

        // Only the two player JS downloads: later calls hit the memory cache.
        XCTAssertEqual(log.urls().map { $0.path }, [
            "/iframe_api",
            "/s/player/abcHASH123/player_ias.vflset/en_GB/base.js"
        ])
        XCTAssertEqual(log.snapshot().first?.value(forHTTPHeaderField: "User-Agent"), YouTubeCipherSolver.playerUserAgent)
        let hashFile = try String(contentsOf: directory.appendingPathComponent("current_hash.txt"), encoding: .utf8)
        XCTAssertEqual(hashFile.trimmingCharacters(in: .whitespacesAndNewlines), "abcHASH123")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("player_abcHASH123.js").path))

        // A fresh solver reads the disk cache without any network.
        YTStubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let cachedSolver = YouTubeCipherSolver(session: makeStubbedSession(), cacheDirectory: directory)
        let cachedSTS = try await cachedSolver.signatureTimestamp()
        XCTAssertEqual(cachedSTS, 20402)
        let cachedN = try await cachedSolver.transformN("abc")
        XCTAssertEqual(cachedN, "abcx")

        // A player bundle without a signatureTimestamp is rejected.
        YTStubURLProtocol.handler = { request in
            guard let url = request.url else { return self.stub(status: 400, body: "") }
            if url.path == "/iframe_api" {
                return self.stub(body: iframe, contentType: "application/javascript")
            }
            return self.stub(body: "var nothing=1;", contentType: "application/javascript")
        }
        let brokenSolver = YouTubeCipherSolver(
            session: makeStubbedSession(),
            cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("yt-broken-\(UUID().uuidString)")
        )
        await expectProviderError(.decoding("YouTube signatureTimestamp not found")) {
            _ = try await brokenSolver.signatureTimestamp()
        }
    }

    // MARK: - Client

    func testClientRequestShapeAndErrorMapping() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: #"{"ok": true}"#)
        }
        let client = YouTubeClient(settings: settings, session: makeStubbedSession(), retryDelays: [])
        let root = try await client.post("browse", body: ["browseId": "FEmusic_home"], client: .webRemix)
        XCTAssertEqual(root["ok"] as? Bool, true)

        let request = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.host, "music.youtube.com")
        XCTAssertEqual(request.url?.path, "/youtubei/v1/browse")
        let query = queryItems(of: request.url)
        XCTAssertEqual(query["prettyPrint"], "false")
        XCTAssertNil(query["key"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Name"), "67")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Version"), "1.20260213.01.00")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "CgtSeededVisitor")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://music.youtube.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://music.youtube.com/")
        XCTAssertTrue((request.value(forHTTPHeaderField: "User-Agent") ?? "").contains("Firefox/140.0"))

        let body = log.bodyObject(at: 0)
        XCTAssertEqual(body["browseId"] as? String, "FEmusic_home")
        let context = try XCTUnwrap(body["context"] as? [String: Any])
        let clientInfo = try XCTUnwrap(context["client"] as? [String: Any])
        XCTAssertEqual(clientInfo["clientName"] as? String, "WEB_REMIX")
        XCTAssertEqual(clientInfo["clientVersion"] as? String, "1.20260213.01.00")
        XCTAssertEqual(clientInfo["gl"] as? String, "US")
        XCTAssertEqual(clientInfo["hl"] as? String, "en")
        XCTAssertEqual(clientInfo["visitorData"] as? String, "CgtSeededVisitor")
        let requestContext = try XCTUnwrap(context["request"] as? [String: Any])
        XCTAssertEqual(requestContext["useSsl"] as? Bool, true)
        XCTAssertEqual((requestContext["internalExperimentFlags"] as? [Any])?.count, 0)
        let userContext = try XCTUnwrap(context["user"] as? [String: Any])
        XCTAssertEqual(userContext["lockedSafetyMode"] as? Bool, false)

        // Error mapping.
        YTStubURLProtocol.handler = { _ in self.stub(status: 404, body: "{}") }
        await expectProviderError(.notFound) {
            _ = try await client.post("browse", body: ["browseId": "missing"])
        }
        YTStubURLProtocol.handler = { _ in self.stub(status: 401, body: "{}") }
        await expectProviderError(.http(401)) {
            _ = try await client.post("browse", body: ["browseId": "missing"])
        }
        YTStubURLProtocol.handler = { _ in self.stub(status: 503, body: "down") }
        await expectProviderError(.offline) {
            _ = try await client.post("browse", body: ["browseId": "missing"])
        }
        YTStubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await expectProviderError(.offline) {
            _ = try await client.post("browse", body: ["browseId": "missing"])
        }
        YTStubURLProtocol.handler = { _ in self.stub(body: "not json") }
        await expectProviderError(.decoding("YouTube sent a response that could not be decoded")) {
            _ = try await client.post("browse", body: ["browseId": "missing"])
        }
    }

    func testClientRetries429And5xxThenThrows() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let client = YouTubeClient(settings: settings, session: makeStubbedSession(), retryDelays: [0, 0])

        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 429, body: "{}")
        }
        await expectProviderError(.http(429)) {
            _ = try await client.post("browse", body: ["browseId": "x"])
        }
        XCTAssertEqual(log.snapshot().count, 3)

        log.reset()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 500, body: "boom")
        }
        await expectProviderError(.offline) {
            _ = try await client.post("browse", body: ["browseId": "x"])
        }
        XCTAssertEqual(log.snapshot().count, 3)

        // Recovers when a retry succeeds.
        log.reset()
        let counter = YTCounter()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            if counter.next() == 1 {
                return self.stub(status: 429, body: "{}")
            }
            return self.stub(body: #"{"ok": true}"#)
        }
        let root = try await client.post("browse", body: ["browseId": "x"])
        XCTAssertEqual(root["ok"] as? Bool, true)
        XCTAssertEqual(log.snapshot().count, 2)
    }

    func testClientVisitorBootstrapAndRefreshCooldown() async throws {
        let settings = try makeSettings()
        let clock = YTClock(Date(timeIntervalSince1970: 1_000_000))
        let log = YTRequestLog()
        let swCount = YTCounter()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "music.youtube.com", url.path == "/sw.js_data" {
                _ = swCount.next()
                return self.stub(body: ")]}'\n[[null,null,[7,\"other\",\"CgtFetchedVisitor\"]]]")
            }
            return self.stub(body: "{}")
        }
        let client = YouTubeClient(
            settings: settings,
            session: makeStubbedSession(),
            retryDelays: [],
            now: { clock.now }
        )

        // First request bootstraps visitorData from sw.js_data and persists it.
        _ = try await client.post("browse", body: ["browseId": "x"])
        XCTAssertEqual(swCount.current(), 1)
        XCTAssertEqual(settings.string("youtube_visitor_data"), "CgtFetchedVisitor")
        let firstBrowse = try XCTUnwrap(log.snapshot().last)
        XCTAssertEqual(firstBrowse.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "CgtFetchedVisitor")

        // Second request uses the cached value: no new sw.js_data call.
        _ = try await client.post("browse", body: ["browseId": "x"])
        XCTAssertEqual(swCount.current(), 1)
        XCTAssertEqual(log.snapshot().count, 3)

        // refreshVisitorData fetches a fresh identity...
        let refreshed = await client.refreshVisitorData()
        XCTAssertEqual(refreshed, "CgtFetchedVisitor")
        XCTAssertEqual(swCount.current(), 2)
        // ...then honours the 5-minute cooldown (no fetch, nil = not fresh).
        let insideCooldown = await client.refreshVisitorData()
        XCTAssertNil(insideCooldown)
        XCTAssertEqual(swCount.current(), 2)
        // After the cooldown a new fetch is allowed.
        clock.now = clock.now.addingTimeInterval(301)
        let afterCooldown = await client.refreshVisitorData()
        XCTAssertEqual(afterCooldown, "CgtFetchedVisitor")
        XCTAssertEqual(swCount.current(), 3)
    }

    // MARK: - Provider: catalogue

    func testProviderHomeSearchAndSearchMoreWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/youtubei/v1/browse" {
                return self.stub(body: YTFIxture.homeResponse)
            }
            if url.path == "/youtubei/v1/search" {
                if self.queryItems(of: url)["ctoken"] != nil {
                    return self.stub(body: YTFIxture.searchMoreResponse)
                }
                return self.stub(body: YTFIxture.searchResponse)
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())

        let shelves = try await provider.home()
        XCTAssertEqual(shelves.map { $0.title }, ["Quick picks", "Recommended albums"])
        XCTAssertEqual(shelves[0].items.map { $0.id }, ["home1"])
        XCTAssertEqual(shelves[1].items.map { $0.id }, ["MPREb_album1"])

        let homeBody = log.bodyObject(at: 0)
        XCTAssertEqual(homeBody["browseId"] as? String, "FEmusic_home")
        XCTAssertEqual(clientContext(homeBody)["clientName"] as? String, "WEB_REMIX")

        let tracks = try await provider.search("neon", kind: .tracks, offset: 10, limit: 5)
        XCTAssertEqual(tracks.tracks.map { $0.id }, ["vid123", "vidatv"])
        XCTAssertEqual(tracks.next, "TOKEN_1")

        // Each kind sends its exact YouTube filter params.
        _ = try await provider.search("neon", kind: .albums)
        _ = try await provider.search("neon", kind: .artists)
        _ = try await provider.search("neon", kind: .playlists)
        let searchIndices = log.snapshot().enumerated()
            .filter { $0.element.url?.path == "/youtubei/v1/search" }
            .map { $0.offset }
        XCTAssertEqual(searchIndices.count, 4)
        let bodies = searchIndices.map { log.bodyObject(at: $0) }
        XCTAssertEqual(bodies[0]["query"] as? String, "neon")
        XCTAssertEqual(bodies[0]["params"] as? String, "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D")
        XCTAssertEqual(bodies[1]["params"] as? String, "EgWKAQIYAWoKEAkQChAFEAMQBA%3D%3D")
        XCTAssertEqual(bodies[2]["params"] as? String, "EgWKAQIgAWoKEAkQChAFEAMQBA%3D%3D")
        XCTAssertEqual(bodies[3]["params"] as? String, "EgeKAQQoAEABagoQAxAEEAoQCRAF")

        // Continuation token is percent-encoded into the query string.
        let token = "TOK+EN/1="
        let more = try await provider.searchMore(token)
        XCTAssertEqual(more.tracks.map { $0.id }, ["more1"])
        XCTAssertNil(more.next)
        let moreRequest = try XCTUnwrap(log.snapshot().last)
        XCTAssertEqual(moreRequest.url?.path, "/youtubei/v1/search")
        let moreQuery = queryItems(of: moreRequest.url)
        XCTAssertEqual(moreQuery["ctoken"], token)
        XCTAssertEqual(moreQuery["continuation"], token)
        XCTAssertEqual(moreQuery["type"], "next")
        XCTAssertEqual(moreQuery["prettyPrint"], "false")
        XCTAssertTrue(moreRequest.url?.absoluteString.contains("ctoken=TOK%2BEN%2F1%3D") == true)
        XCTAssertEqual(clientContext(log.lastBodyObject())["clientName"] as? String, "WEB_REMIX")
    }

    func testProviderTrackPlaylistArtistRelatedWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            let body = log.lastBodyObject()
            switch url.path {
            case "/youtubei/v1/player":
                return self.stub(body: YTFIxture.playerMetadataResponse)
            case "/youtubei/v1/next":
                return self.stub(body: YTFIxture.nextResponse)
            case "/youtubei/v1/browse":
                let browseID = body["browseId"] as? String ?? ""
                if browseID.hasPrefix("UC") {
                    return self.stub(body: YTFIxture.artistResponse)
                }
                return self.stub(body: YTFIxture.playlistResponse)
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())

        // track(id:)
        let track = try await provider.track(id: "vid123")
        XCTAssertEqual(track.id, "vid123")
        XCTAssertEqual(track.title, "Midnight Drive")
        XCTAssertEqual(track.artists, ["Neon Artist"])
        XCTAssertEqual(track.duration, 225, accuracy: 0.0001)
        XCTAssertEqual(track.thumbnailURL, "https://i.ytimg.com/vi/vid123/maxresdefault.jpg")
        XCTAssertEqual(track.source, .youtube)
        let playerBody = log.lastBodyObject()
        XCTAssertEqual(playerBody["videoId"] as? String, "vid123")
        XCTAssertEqual(clientContext(playerBody)["clientName"] as? String, "WEB_REMIX")

        // playlist(id:) prepends VL when missing.
        let playlist = try await provider.playlist(id: "PLmix")
        XCTAssertEqual(playlist.id, "VLPLmix")
        XCTAssertEqual(playlist.title, "Late Night Mix")
        XCTAssertEqual(playlist.subtitle, "Playlist • Neon Artist")
        XCTAssertEqual(playlist.tracks.map { $0.id }, ["p1", "p3"])
        XCTAssertEqual(log.lastBodyObject()["browseId"] as? String, "VLPLmix")

        // Album browse ids (MPRE…) are not prefixed with VL.
        let album = try await provider.playlist(id: "MPREb_album1")
        XCTAssertEqual(album.id, "MPREb_album1")
        XCTAssertEqual(album.tracks.map { $0.album }, ["Late Night Mix", "Late Night Mix"])
        XCTAssertEqual(log.lastBodyObject()["browseId"] as? String, "MPREb_album1")

        // OLAK album ids are normalized to VLOLAK… and still get the album
        // header fill through the provider path.
        let olakAlbum = try await provider.playlist(id: "OLAK5uy_abc")
        XCTAssertEqual(olakAlbum.id, "VLOLAK5uy_abc")
        XCTAssertEqual(olakAlbum.tracks.map { $0.album }, ["Late Night Mix", "Late Night Mix"])
        XCTAssertEqual(log.lastBodyObject()["browseId"] as? String, "VLOLAK5uy_abc")

        // artist(id:)
        let artist = try await provider.artist(id: "UCartist1")
        XCTAssertEqual(artist.id, "UCartist1")
        XCTAssertEqual(artist.name, "Neon Artist")
        XCTAssertEqual(artist.topTracks.map { $0.id }, ["top1"])
        XCTAssertEqual(artist.albums.map { $0.id }, ["MPREb_album1", "VLOLAK5uy_single", "VLOLAK5uy_ep"])
        XCTAssertEqual(artist.playlists.map { $0.id }, ["VLPLmix"])
        XCTAssertEqual(log.lastBodyObject()["browseId"] as? String, "UCartist1")

        // related(trackID:)
        let related = try await provider.related(trackID: "seed")
        XCTAssertEqual(related.map { $0.id }, ["rel1"])
        XCTAssertEqual(related.first?.title, "Related One")
        XCTAssertEqual(related.first?.artists ?? [], ["Neon Artist"])
        XCTAssertEqual(try XCTUnwrap(related.first).duration, 245, accuracy: 0.0001)
        let nextBody = log.lastBodyObject()
        XCTAssertEqual(nextBody["videoId"] as? String, "seed")
        XCTAssertEqual(nextBody["playlistId"] as? String, "RDAMVMseed")
        XCTAssertEqual(nextBody["isAudioOnly"] as? Bool, true)

        let requestCount = log.snapshot().count
        await expectProviderError(.notFound) { _ = try await provider.track(id: "   ") }
        await expectProviderError(.notFound) { _ = try await provider.playlist(id: " ") }
        await expectProviderError(.notFound) { _ = try await provider.artist(id: "") }
        await expectProviderError(.notFound) { _ = try await provider.related(trackID: "") }
        XCTAssertEqual(log.snapshot().count, requestCount)
    }

    func testProviderPlaylistRetriesBlankPageThenSucceeds() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let counter = YTCounter()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            if counter.next() <= 2 {
                return self.stub(body: "{}")
            }
            return self.stub(body: YTFIxture.playlistResponse)
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        let page = try await provider.playlist(id: "PLmix")
        XCTAssertEqual(page.title, "Late Night Mix")
        XCTAssertEqual(page.tracks.map { $0.id }, ["p1", "p3"])
        XCTAssertEqual(log.snapshot().count, 3)
        for index in 0..<log.count() {
            XCTAssertEqual(log.bodyObject(at: index)["browseId"] as? String, "VLPLmix")
        }
    }

    func testProviderPlaylistGivesUpAfterFourBlankPages() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        await expectProviderError(.unavailable) {
            _ = try await provider.playlist(id: "VLPLblank")
        }
        XCTAssertEqual(log.snapshot().count, 4)
    }

    func testProviderLibraryAndRateRequireSignIn() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        await expectProviderError(.signInRequired) {
            _ = try await provider.library()
        }
        await expectProviderError(.signInRequired) {
            try await provider.rate(trackID: "vid123", rating: .liked)
        }
    }

    // MARK: - Provider: stream resolution

    private func playerResponse(formats: String, hls: String? = nil, status: String = "OK", reason: String? = nil) -> String {
        var streaming = "\"adaptiveFormats\": [\(formats)]"
        if let hls {
            streaming += ", \"hlsManifestUrl\": \"\(hls)\""
        }
        let reasonField = reason.map { ", \"reason\": \"\($0)\"" } ?? ""
        return """
        {
          "playabilityStatus": {"status": "\(status)"\(reasonField)},
          "streamingData": {\(streaming)}
        }
        """
    }

    private func makeStreamProvider(
        settings: SettingsStore,
        session: URLSession,
        clock: YTClock? = nil,
        cipher: YouTubeCipherSolver? = nil
    ) throws -> YouTubeProvider {
        let client: YouTubeClient
        if let clock {
            client = YouTubeClient(
                settings: settings,
                session: session,
                retryDelays: [],
                now: { clock.now }
            )
        } else {
            client = YouTubeClient(settings: settings, session: session, retryDelays: [])
        }
        let solver = try cipher ?? makeCipher(session: session)
        return YouTubeProvider(client: client, cipher: solver, playlistRetryDelays: [0, 0, 0])
    }

    func testResolveStreamPrefersMP4ADeciphersCipherAndTransformsN() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let response = playerResponse(formats: """
        {"itag": 251, "url": "https://rr1.googlevideo.com/videoplayback?itag=251&expire=1766400000", "mimeType": "audio/webm; codecs=\\"opus\\"", "bitrate": 130000, "audioQuality": "AUDIO_QUALITY_MEDIUM", "audioChannels": 2},
        {"itag": 139, "url": "https://rr1.googlevideo.com/videoplayback?itag=139&expire=1766400000", "mimeType": "audio/mp4; codecs=\\"mp4a.40.5\\"", "bitrate": 48000, "audioQuality": "AUDIO_QUALITY_LOW", "audioChannels": 2},
        {"itag": 140, "signatureCipher": "s=abcdef&sp=sig&url=https%3A%2F%2Frr1.googlevideo.com%2Fvideoplayback%3Fitag%3D140%26expire%3D1766400000%26n%3Dabc%26file%3Dx", "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"", "bitrate": 128000, "audioQuality": "AUDIO_QUALITY_MEDIUM", "audioChannels": 2}
        """)
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: response)
        }
        let provider = try makeStreamProvider(settings: settings, session: makeStubbedSession())
        let track = Track(id: "vid123", title: "Midnight Drive", source: .youtube)
        let stream = try await provider.resolveStream(track)

        XCTAssertEqual(stream.url.host, "rr1.googlevideo.com")
        XCTAssertEqual(stream.url.path, "/videoplayback")
        let query = queryItems(of: stream.url)
        XCTAssertEqual(query["itag"], "140")
        XCTAssertEqual(query["sig"], "fedcba")
        XCTAssertEqual(query["n"], "abcx")
        XCTAssertEqual(query["file"], "x")
        XCTAssertEqual(query["expire"], "1766400000")
        XCTAssertEqual(stream.expiresAt, Date(timeIntervalSince1970: 1766400000))
        XCTAssertEqual(stream.codec, "aac")
        XCTAssertEqual(stream.headers["Origin"], "https://music.youtube.com")
        XCTAssertEqual(stream.headers["Referer"], "https://music.youtube.com/")
        XCTAssertEqual(stream.headers["User-Agent"], YTClientConfig.visionOS.userAgent)

        // Player request: VISIONOS first, with playbackContext + sts.
        XCTAssertEqual(log.snapshot().count, 1)
        let request = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(request.url?.path, "/youtubei/v1/player")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Name"), "101")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "CgtSeededVisitor")
        let body = log.bodyObject(at: 0)
        XCTAssertEqual(body["videoId"] as? String, "vid123")
        XCTAssertEqual(body["contentCheckOk"] as? Bool, true)
        XCTAssertEqual(body["racyCheckOk"] as? Bool, true)
        let client = clientContext(body)
        XCTAssertEqual(client["clientName"] as? String, "VISIONOS")
        XCTAssertEqual(client["clientVersion"] as? String, "0.1")
        XCTAssertEqual(client["visitorData"] as? String, "CgtSeededVisitor")
        let playback = try XCTUnwrap(body["playbackContext"] as? [String: Any])
        let contentPlayback = try XCTUnwrap(playback["contentPlaybackContext"] as? [String: Any])
        XCTAssertEqual(contentPlayback["html5Preference"] as? String, "HTML5_PREF_WANTS")
        XCTAssertEqual(contentPlayback["signatureTimestamp"] as? Int, 20402)
    }

    func testResolveStreamFallsBackAcrossClientsAndToHLS() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)

        // Part A: VISIONOS unavailable → ANDROID_VR 1.65.10 resolves with a
        // direct mp4a 141 URL (n still transformed).
        let logA = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            logA.record(request)
            let body = logA.lastBodyObject()
            let clientName = self.clientContext(body)["clientName"] as? String
            if clientName == "VISIONOS" {
                return self.stub(body: self.playerResponse(formats: "", status: "ERROR", reason: "Video unavailable"))
            }
            return self.stub(body: self.playerResponse(formats: """
            {"itag": 141, "url": "https://rr1.googlevideo.com/videoplayback?itag=141&expire=1766400100&n=abc", "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"", "bitrate": 256000, "audioQuality": "AUDIO_QUALITY_HIGH", "audioChannels": 2}
            """))
        }
        let providerA = try makeStreamProvider(settings: settings, session: makeStubbedSession())
        let streamA = try await providerA.resolveStream(Track(id: "vid123", title: "X", source: .youtube))
        XCTAssertEqual(queryItems(of: streamA.url)["itag"], "141")
        XCTAssertEqual(queryItems(of: streamA.url)["n"], "abcx")
        XCTAssertEqual(streamA.expiresAt, Date(timeIntervalSince1970: 1766400100))
        XCTAssertEqual(streamA.headers["User-Agent"], YTClientConfig.androidVR165.userAgent)
        XCTAssertEqual(logA.snapshot().count, 2)
        let secondRequest = try XCTUnwrap(logA.snapshot().last)
        let secondBody = logA.bodyObject(at: 1)
        XCTAssertEqual(clientContext(secondBody)["clientName"] as? String, "ANDROID_VR")
        XCTAssertEqual(clientContext(secondBody)["clientVersion"] as? String, "1.65.10")
        XCTAssertEqual(secondRequest.value(forHTTPHeaderField: "X-YouTube-Client-Name"), "28")

        // Part B: only opus formats → hlsManifestUrl fallback.
        let logB = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            logB.record(request)
            return self.stub(body: self.playerResponse(
                formats: #"{"itag": 251, "url": "https://rr1.googlevideo.com/videoplayback?itag=251", "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 130000, "audioQuality": "AUDIO_QUALITY_MEDIUM", "audioChannels": 2}"#,
                hls: "https://manifest.googlevideo.com/api/manifest/hls_variant/playlist/index.m3u8?expire=1766400200"
            ))
        }
        let providerB = try makeStreamProvider(settings: settings, session: makeStubbedSession())
        let streamB = try await providerB.resolveStream(Track(id: "vid123", title: "X", source: .youtube))
        XCTAssertEqual(streamB.url.absoluteString, "https://manifest.googlevideo.com/api/manifest/hls_variant/playlist/index.m3u8?expire=1766400200")
        XCTAssertEqual(streamB.codec, "aac")
        XCTAssertEqual(streamB.expiresAt, Date(timeIntervalSince1970: 1766400200))
        XCTAssertEqual(streamB.headers["Origin"], "https://music.youtube.com")
        XCTAssertEqual(logB.snapshot().count, 1)

        // Part C: no AAC format and no HLS → tries all three clients, then
        // throws .unavailable.
        let logC = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            logC.record(request)
            return self.stub(body: self.playerResponse(formats: #"{"itag": 251, "url": "https://rr1.googlevideo.com/videoplayback?itag=251", "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 130000, "audioChannels": 2}"#))
        }
        let providerC = try makeStreamProvider(settings: settings, session: makeStubbedSession())
        await expectProviderError(.unavailable) {
            _ = try await providerC.resolveStream(Track(id: "vid123", title: "X", source: .youtube))
        }
        XCTAssertEqual(logC.snapshot().count, 3)
        let clientNames = (0..<logC.count()).map { self.clientContext(logC.bodyObject(at: $0))["clientName"] as? String ?? "" }
        XCTAssertEqual(clientNames, ["VISIONOS", "ANDROID_VR", "ANDROID_VR"])
        let versions = (0..<logC.count()).map { self.clientContext(logC.bodyObject(at: $0))["clientVersion"] as? String ?? "" }
        XCTAssertEqual(versions, ["0.1", "1.65.10", "1.43.32"])

        // Part D: UNPLAYABLE → .unavailable.
        YTStubURLProtocol.handler = { _ in
            self.stub(body: self.playerResponse(formats: "", status: "UNPLAYABLE", reason: "Age restricted"))
        }
        let providerD = try makeStreamProvider(settings: settings, session: makeStubbedSession())
        await expectProviderError(.unavailable) {
            _ = try await providerD.resolveStream(Track(id: "vid123", title: "X", source: .youtube))
        }
    }

    func testResolveStreamHealsVisitorDataOnBotGateOnce() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings, "CgtOldVisitor")
        let clock = YTClock(Date(timeIntervalSince1970: 2_000_000))
        let log = YTRequestLog()
        let swCount = YTCounter()
        let gate = "Sign in to confirm you\u{2019}re not a bot"
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/sw.js_data" {
                _ = swCount.next()
                return self.stub(body: ")]}'\n[[null,null,[7,\"other\",\"CgtNewVisitor\"]]]")
            }
            let body = log.lastBodyObject()
            let visitor = self.clientContext(body)["visitorData"] as? String
            if visitor == "CgtNewVisitor" {
                return self.stub(body: self.playerResponse(formats: """
                {"itag": 141, "url": "https://rr1.googlevideo.com/videoplayback?itag=141&expire=1766400300", "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"", "bitrate": 256000, "audioQuality": "AUDIO_QUALITY_HIGH", "audioChannels": 2}
                """))
            }
            return self.stub(body: self.playerResponse(formats: "", status: "LOGIN_REQUIRED", reason: gate))
        }
        let provider = try makeStreamProvider(settings: settings, session: makeStubbedSession(), clock: clock)
        let stream = try await provider.resolveStream(Track(id: "vid123", title: "X", source: .youtube))

        XCTAssertEqual(queryItems(of: stream.url)["itag"], "141")
        let allRequests = log.snapshot()
        let playerIndices = allRequests.enumerated()
            .filter { $0.element.url?.path == "/youtubei/v1/player" }
            .map { $0.offset }
        XCTAssertEqual(playerIndices.count, 4) // 3 gated + 1 healed
        XCTAssertEqual(swCount.current(), 1)
        XCTAssertEqual(settings.string("youtube_visitor_data"), "CgtNewVisitor")

        let firstBody = log.bodyObject(at: playerIndices[0])
        XCTAssertEqual(clientContext(firstBody)["visitorData"] as? String, "CgtOldVisitor")
        let healedIndex = try XCTUnwrap(playerIndices.last)
        let healedRequest = allRequests[healedIndex]
        XCTAssertEqual(healedRequest.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "CgtNewVisitor")
        let healedBody = log.bodyObject(at: healedIndex)
        XCTAssertEqual(clientContext(healedBody)["visitorData"] as? String, "CgtNewVisitor")
        XCTAssertEqual(clientContext(healedBody)["clientName"] as? String, "VISIONOS")
    }

    func testResolveStreamThrowsOfflineWhenBotGatePersistsAndRespectsCooldown() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings, "CgtOldVisitor")
        let clock = YTClock(Date(timeIntervalSince1970: 3_000_000))
        let log = YTRequestLog()
        let swCount = YTCounter()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/sw.js_data" {
                _ = swCount.next()
                return self.stub(body: ")]}'\n[[null,null,[7,\"other\",\"CgtNewVisitor\"]]]")
            }
            return self.stub(body: self.playerResponse(
                formats: "",
                status: "LOGIN_REQUIRED",
                reason: "Sign in to confirm you're not a bot"
            ))
        }
        let provider = try makeStreamProvider(settings: settings, session: makeStubbedSession(), clock: clock)
        let track = Track(id: "vid123", title: "X", source: .youtube)

        await expectProviderError(.offline) {
            _ = try await provider.resolveStream(track)
        }
        // 3 gated clients, heal once, 3 gated clients again.
        XCTAssertEqual(log.snapshot().filter { $0.url?.path == "/youtubei/v1/player" }.count, 6)
        XCTAssertEqual(swCount.current(), 1)
        XCTAssertEqual(settings.string("youtube_visitor_data"), "CgtNewVisitor")

        // Inside the 5-minute cooldown the identity is not refreshed again,
        // so only the single gated pass runs (no wasted retry).
        await expectProviderError(.offline) {
            _ = try await provider.resolveStream(track)
        }
        XCTAssertEqual(log.snapshot().filter { $0.url?.path == "/youtubei/v1/player" }.count, 9)
        XCTAssertEqual(swCount.current(), 1)

        // After the cooldown a heal is attempted again.
        clock.now = clock.now.addingTimeInterval(301)
        await expectProviderError(.offline) {
            _ = try await provider.resolveStream(track)
        }
        XCTAssertEqual(log.snapshot().filter { $0.url?.path == "/youtubei/v1/player" }.count, 15)
        XCTAssertEqual(swCount.current(), 2)
    }
}
