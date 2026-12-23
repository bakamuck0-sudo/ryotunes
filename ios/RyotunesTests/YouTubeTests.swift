import CryptoKit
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

    static let cardSearchResponse = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicResponsiveListItemRenderer": {
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Album Card"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Artist • Album • 2020"}]}}}
                ],
                "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/card-alb=w120-h120-l90-rj", "width": 120}]}}},
                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_card1"}}
              }
            },
            {
              "musicResponsiveListItemRenderer": {
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Artist Card"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Artist"}]}}}
                ],
                "thumbnail": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/card-art=w120-h120-l90-rj", "width": 120}]}}},
                "navigationEndpoint": {"browseEndpoint": {"browseId": "UCcard1"}}
              }
            },
            {
              "musicTwoRowItemRenderer": {
                "title": {"runs": [{"text": "Playlist Card"}]},
                "subtitle": {"runs": [{"text": "Playlist"}]},
                "thumbnailRenderer": {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [{"url": "https://lh3.googleusercontent.com/card-pl=w120-h120-l90-rj", "width": 120}]}}},
                "navigationEndpoint": {"browseEndpoint": {"browseId": "VLPLcard"}}
              }
            },
            {
              "musicResponsiveListItemRenderer": {
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Release Album"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Album • 2021"}]}}}
                ],
                "navigationEndpoint": {"browseEndpoint": {"browseId": "VLOLAK5uy_card"}}
              }
            },
            {
              "musicResponsiveListItemRenderer": {
                "playlistItemData": {"videoId": "cardsong"},
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Card Song"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Artist • 3:00"}]}}}
                ]
              }
            },
            {
              "musicResponsiveListItemRenderer": {
                "isVideo": true,
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Card Video Album"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Artist"}]}}}
                ],
                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_cardvideo"}}
              }
            },
            {
              "musicResponsiveListItemRenderer": {
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "No ID"}]}}}
                ]
              }
            },
            {
              "musicResponsiveListItemRenderer": {
                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_notitle"}}
              }
            }
          ],
          "continuations": [
            {"nextContinuationData": {"continuation": "CARD_TOKEN"}}
          ]
        }
      }
    }
    """

    static let cardSearchMoreResponse = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicResponsiveListItemRenderer": {
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "More Album"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Album • 2022"}]}}}
                ],
                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_card2"}}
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

    // MARK: Pass 5 fixtures (auth / library / rate)

    static let accountMenuResponse = """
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
                        "musicAccountMenuRenderer": {
                          "header": {
                            "activeAccountHeaderRenderer": {
                              "accountName": {"runs": [{"text": "Neon Listener"}]},
                              "email": {"runs": [{"text": "neon@example.com"}]},
                              "channelHandle": {"runs": [{"text": "@neon"}]},
                              "browseId": "UCchannel1"
                            }
                          }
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

    static let likedPage1 = """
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
                        "musicShelfRenderer": {
                          "contents": [
                            {
                              "musicResponsiveListItemRenderer": {
                                "playlistItemData": {"videoId": "liked1"},
                                "flexColumns": [
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Liked One"}]}}},
                                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                                    {"text": " • "},
                                    {"text": "3:00"}
                                  ]}}}
                                ]
                              }
                            }
                          ],
                          "continuations": [
                            {"nextContinuationData": {"continuation": "LIKED_MORE"}}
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

    static let likedPage2 = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicResponsiveListItemRenderer": {
                "playlistItemData": {"videoId": "liked2"},
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Liked Two"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [
                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}},
                    {"text": " • "},
                    {"text": "2:30"}
                  ]}}}
                ]
              }
            }
          ]
        }
      }
    }
    """

    /// First liked-tracks page whose continuation token repeats forever; the
    /// provider must stop after one repeat instead of looping.
    static let likedLoopFirstPage = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicResponsiveListItemRenderer": {
                "playlistItemData": {"videoId": "loop1"},
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Loop One"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "3:00"}]}}}
                ]
              }
            }
          ],
          "continuations": [
            {"nextContinuationData": {"continuation": "LOOP"}}
          ]
        }
      }
    }
    """

    static let likedLoopMorePage = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicResponsiveListItemRenderer": {
                "playlistItemData": {"videoId": "loop2"},
                "flexColumns": [
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Loop Two"}]}}},
                  {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "2:00"}]}}}
                ]
              }
            }
          ],
          "continuations": [
            {"nextContinuationData": {"continuation": "LOOP"}}
          ]
        }
      }
    }
    """

    static let playlistsGridPage = """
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
                        "musicShelfRenderer": {
                          "contents": [
                            {
                              "musicTwoRowItemRenderer": {
                                "title": {"runs": [{"text": "Liked Mix"}]},
                                "subtitle": {"runs": [{"text": "Playlist"}]},
                                "navigationEndpoint": {"browseEndpoint": {"browseId": "VLPLliked1"}}
                              }
                            }
                          ],
                          "continuations": [
                            {"nextContinuationData": {"continuation": "PL_MORE"}}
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

    static let playlistsMorePage = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicTwoRowItemRenderer": {
                "title": {"runs": [{"text": "Second Mix"}]},
                "subtitle": {"runs": [{"text": "Playlist"}]},
                "navigationEndpoint": {"browseEndpoint": {"browseId": "VLPLliked2"}}
              }
            }
          ]
        }
      }
    }
    """

    static let albumsGridPage = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicTwoRowItemRenderer": {
                "title": {"runs": [{"text": "Saved Album"}]},
                "subtitle": {"runs": [{"text": "Album • Neon Artist"}]},
                "navigationEndpoint": {"browseEndpoint": {"browseId": "MPREb_saved"}}
              }
            }
          ]
        }
      }
    }
    """

    static let artistsGridPage = """
    {
      "contents": {
        "musicShelfRenderer": {
          "contents": [
            {
              "musicTwoRowItemRenderer": {
                "title": {"runs": [{"text": "Neon Artist"}]},
                "subtitle": {"runs": [{"text": "Artist"}]},
                "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}
              }
            }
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
        retryDelays: [TimeInterval] = [],
        auth: (@Sendable () async -> YouTubeAuth?)? = nil,
        onAuthRejected: (@Sendable () async -> Void)? = nil
    ) throws -> YouTubeProvider {
        let client = YouTubeClient(
            settings: settings,
            session: session,
            retryDelays: retryDelays,
            auth: auth,
            onAuthRejected: onAuthRejected
        )
        let solver = try cipher ?? makeCipher(session: session)
        return YouTubeProvider(client: client, cipher: solver, playlistRetryDelays: [0, 0, 0])
    }

    /// A signed-in YouTube session whose SAPISID expires far in the future,
    /// so tests that run against the real clock treat it as valid.
    private func makeTestAuth(
        sapisid: String = "TEST_SAPISID",
        accountName: String? = "Neon Listener",
        email: String? = "neon@example.com",
        channelID: String? = "UCchannel1"
    ) -> YouTubeAuth {
        YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(
                    name: "SAPISID",
                    value: sapisid,
                    domain: ".youtube.com",
                    path: "/",
                    expiresAt: Date(timeIntervalSince1970: 4_000_000_000),
                    secure: true
                ),
                YouTubeAuth.Cookie(
                    name: "PREF",
                    value: "f1=1",
                    domain: ".youtube.com",
                    path: "/",
                    expiresAt: nil,
                    secure: false
                ),
                YouTubeAuth.Cookie(
                    name: "SID",
                    value: "google-sid",
                    domain: ".google.com",
                    path: "/",
                    expiresAt: nil,
                    secure: true
                )
            ],
            accountName: accountName,
            email: email,
            channelID: channelID,
            updatedAt: Date()
        )
    }

    private func makeHTTPCookie(
        name: String,
        value: String,
        domain: String,
        expires: Date? = nil,
        secure: Bool = false
    ) throws -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: "/"
        ]
        if let expires { properties[.expires] = expires }
        if secure { properties[.secure] = "TRUE" }
        return try XCTUnwrap(HTTPCookie(properties: properties))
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

    func testSearchCardPageParsingFiltersKindsAndTokens() throws {
        let root = try parseJSON(YTFIxture.cardSearchResponse)

        let albums = YouTubeParser.searchCardPage(from: root, kind: .albums)
        XCTAssertTrue(albums.tracks.isEmpty)
        XCTAssertEqual(albums.items.map(\.id), ["MPREb_card1", "VLOLAK5uy_card"])
        XCTAssertEqual(albums.items.map(\.kind), [.album, .album])
        XCTAssertEqual(albums.items.map(\.title), ["Album Card", "Release Album"])
        XCTAssertEqual(albums.items[0].subtitle, "Artist • Album • 2020")
        XCTAssertEqual(
            albums.items[0].thumbnailURL?.absoluteString,
            "https://lh3.googleusercontent.com/card-alb=w544-h544-l90-rj"
        )
        XCTAssertEqual(albums.items[0].provider, .youtube)
        XCTAssertEqual(albums.next, "albums|CARD_TOKEN")

        let artists = YouTubeParser.searchCardPage(from: root, kind: .artists)
        XCTAssertTrue(artists.tracks.isEmpty)
        XCTAssertEqual(artists.items.map(\.id), ["UCcard1"])
        XCTAssertEqual(artists.items.map(\.kind), [.artist])
        XCTAssertEqual(artists.items[0].title, "Artist Card")
        XCTAssertEqual(artists.items[0].subtitle, "Artist")
        XCTAssertEqual(
            artists.items[0].thumbnailURL?.absoluteString,
            "https://lh3.googleusercontent.com/card-art=w544-h544-l90-rj"
        )
        XCTAssertEqual(artists.next, "artists|CARD_TOKEN")

        let playlists = YouTubeParser.searchCardPage(from: root, kind: .playlists)
        XCTAssertTrue(playlists.tracks.isEmpty)
        XCTAssertEqual(playlists.items.map(\.id), ["VLPLcard"])
        XCTAssertEqual(playlists.items.map(\.kind), [.playlist])
        XCTAssertEqual(playlists.items[0].title, "Playlist Card")
        XCTAssertEqual(playlists.items[0].subtitle, "Playlist")
        XCTAssertEqual(playlists.next, "playlists|CARD_TOKEN")

        // Token codec: raw continuations stay track tokens.
        XCTAssertEqual(YouTubeParser.encodeSearchToken(kind: .tracks, continuation: "RAW"), "RAW")
        XCTAssertEqual(
            YouTubeParser.encodeSearchToken(kind: .albums, continuation: "CARD_TOKEN"),
            "albums|CARD_TOKEN"
        )
        XCTAssertNil(YouTubeParser.encodeSearchToken(kind: .albums, continuation: ""))
        let raw = try XCTUnwrap(YouTubeParser.decodeSearchToken("TOK+EN/1="))
        XCTAssertEqual(raw.kind, .tracks)
        XCTAssertEqual(raw.continuation, "TOK+EN/1=")
        let card = try XCTUnwrap(YouTubeParser.decodeSearchToken("artists|NEXT"))
        XCTAssertEqual(card.kind, .artists)
        XCTAssertEqual(card.continuation, "NEXT")
        XCTAssertNil(YouTubeParser.decodeSearchToken("albums|"))
        XCTAssertNil(YouTubeParser.decodeSearchToken(""))

        // Song-only search responses yield no cards and no continuation.
        let songsOnly = YouTubeParser.searchCardPage(from: try parseJSON(YTFIxture.searchResponse), kind: .albums)
        XCTAssertTrue(songsOnly.items.isEmpty)
        XCTAssertNil(songsOnly.next)

        // A page with cards but no continuation emits no token.
        let more = YouTubeParser.searchCardPage(
            from: try parseJSON(YTFIxture.cardSearchMoreResponse),
            kind: .albums
        )
        XCTAssertEqual(more.items.map(\.id), ["MPREb_card2"])
        XCTAssertNil(more.next)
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

    func testProviderCardSearchAndSearchMoreWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/youtubei/v1/search" {
                if self.queryItems(of: url)["ctoken"] != nil {
                    return self.stub(body: YTFIxture.cardSearchMoreResponse)
                }
                return self.stub(body: YTFIxture.cardSearchResponse)
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        XCTAssertEqual(provider.supportedSearchKinds, [.tracks, .albums, .artists, .playlists])

        let albums = try await provider.search("neon", kind: .albums)
        XCTAssertTrue(albums.tracks.isEmpty)
        XCTAssertEqual(albums.items.map(\.id), ["MPREb_card1", "VLOLAK5uy_card"])
        XCTAssertEqual(albums.next, "albums|CARD_TOKEN")
        XCTAssertEqual(log.bodyObject(at: 0)["params"] as? String, "EgWKAQIYAWoKEAkQChAFEAMQBA%3D%3D")

        let token = try XCTUnwrap(albums.next)
        let more = try await provider.searchMore(token)
        XCTAssertTrue(more.tracks.isEmpty)
        XCTAssertEqual(more.items.map(\.id), ["MPREb_card2"])
        XCTAssertNil(more.next)
        let moreRequest = try XCTUnwrap(log.snapshot().last)
        XCTAssertEqual(moreRequest.url?.path, "/youtubei/v1/search")
        let moreQuery = queryItems(of: moreRequest.url)
        XCTAssertEqual(moreQuery["ctoken"], "CARD_TOKEN")
        XCTAssertEqual(moreQuery["continuation"], "CARD_TOKEN")
        XCTAssertEqual(moreQuery["type"], "next")
        XCTAssertEqual(moreQuery["prettyPrint"], "false")
        XCTAssertTrue(moreRequest.url?.absoluteString.contains("ctoken=CARD_TOKEN") == true)

        let artists = try await provider.search("neon", kind: .artists)
        XCTAssertEqual(artists.items.map(\.id), ["UCcard1"])
        XCTAssertEqual(artists.items.map(\.kind), [.artist])
        XCTAssertEqual(artists.next, "artists|CARD_TOKEN")

        let playlists = try await provider.search("neon", kind: .playlists)
        XCTAssertEqual(playlists.items.map(\.id), ["VLPLcard"])
        XCTAssertEqual(playlists.items.map(\.kind), [.playlist])
        XCTAssertEqual(playlists.next, "playlists|CARD_TOKEN")

        let searchIndices = log.snapshot().enumerated()
            .filter { $0.element.url?.path == "/youtubei/v1/search" }
            .map { $0.offset }
        XCTAssertEqual(searchIndices.count, 4)
        let bodies = searchIndices.map { log.bodyObject(at: $0) }
        XCTAssertEqual(bodies[0]["params"] as? String, "EgWKAQIYAWoKEAkQChAFEAMQBA%3D%3D")
        XCTAssertEqual(bodies[2]["params"] as? String, "EgWKAQIgAWoKEAkQChAFEAMQBA%3D%3D")
        XCTAssertEqual(bodies[3]["params"] as? String, "EgeKAQQoAEABagoQAxAEEAoQCRAF")

        let countBefore = log.count()
        await expectProviderError(.decoding("Invalid YouTube search continuation")) {
            _ = try await provider.searchMore("albums|")
        }
        XCTAssertEqual(log.count(), countBefore)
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

    private func playerResponse(
        formats: String,
        hls: String? = nil,
        status: String = "OK",
        reason: String? = nil,
        loudness: String? = nil
    ) -> String {
        var streaming = "\"adaptiveFormats\": [\(formats)]"
        if let hls {
            streaming += ", \"hlsManifestUrl\": \"\(hls)\""
        }
        let reasonField = reason.map { ", \"reason\": \"\($0)\"" } ?? ""
        let playerConfigField = loudness.map {
            ", \"playerConfig\": {\"audioConfig\": {\"loudnessDb\": \($0)}}"
        } ?? ""
        return """
        {
          "playabilityStatus": {"status": "\(status)"\(reasonField)},
          "streamingData": {\(streaming)}\(playerConfigField)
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

    func testResolveStreamOmitsSessionHeadersEvenWhenSignedIn() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: self.playerResponse(formats: """
            {"itag": 141, "url": "https://rr1.googlevideo.com/videoplayback?itag=141&expire=1766400000", "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"", "bitrate": 256000, "audioQuality": "AUDIO_QUALITY_HIGH", "audioChannels": 2}
            """))
        }
        let auth = makeTestAuth()
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })
        let stream = try await provider.resolveStream(Track(id: "vid123", title: "X", source: .youtube))
        XCTAssertEqual(queryItems(of: stream.url)["itag"], "141")
        XCTAssertEqual(stream.headers["User-Agent"], YTClientConfig.visionOS.userAgent)

        // The signed-in session is not attached to the VISIONOS player request.
        let request = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(request.url?.path, "/youtubei/v1/player")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Name"), "101")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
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

    // MARK: - Auth: SAPISIDHASH / cookie header

    func testSAPISIDHashKnownVector() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let hash = YouTubeAuth.sapisidHash(
            sapisid: "TEST_SAPISID",
            origin: "https://music.youtube.com",
            now: now
        )
        // sha1("1700000000 TEST_SAPISID https://music.youtube.com")
        XCTAssertEqual(hash, "SAPISIDHASH 1700000000_71310cf19f96316399a5d529250337b88ddb02c4")

        // Cross-check against CryptoKit directly.
        let digest = Insecure.SHA1.hash(data: Data("1700000000 TEST_SAPISID https://music.youtube.com".utf8))
        let hex = digest.map { String(format: "%02x", Int($0)) }.joined()
        XCTAssertEqual(hash, "SAPISIDHASH 1700000000_" + hex)

        // The origin participates in the digest.
        let otherOrigin = YouTubeAuth.sapisidHash(sapisid: "TEST_SAPISID", origin: "https://www.youtube.com", now: now)
        XCTAssertTrue(otherOrigin.hasPrefix("SAPISIDHASH 1700000000_"))
        XCTAssertNotEqual(otherOrigin, hash)
    }

    func testCookieHeaderFilteringSortingAndHostPrecedence() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let future = now.addingTimeInterval(3600)
        let cookies: [YouTubeAuth.Cookie] = [
            YouTubeAuth.Cookie(name: "SAPISID", value: "root-sapisid", domain: ".youtube.com", path: "/", expiresAt: future.addingTimeInterval(3600), secure: true),
            YouTubeAuth.Cookie(name: "SAPISID", value: "music-sapisid", domain: ".music.youtube.com", path: "/", expiresAt: future, secure: true),
            YouTubeAuth.Cookie(name: "PREF", value: "f1=1", domain: ".youtube.com", path: "/", expiresAt: nil, secure: false),
            YouTubeAuth.Cookie(name: "EXPIRED", value: "gone", domain: ".youtube.com", path: "/", expiresAt: now.addingTimeInterval(-1), secure: true),
            YouTubeAuth.Cookie(name: "SID", value: "google-sid", domain: ".google.com", path: "/", expiresAt: future, secure: true),
            YouTubeAuth.Cookie(name: "OTHER", value: "x", domain: "notyoutube.com", path: "/", expiresAt: future, secure: true),
            YouTubeAuth.Cookie(name: "HSID", value: "hsid-youtube", domain: "youtube.com", path: "/", expiresAt: nil, secure: true)
        ]

        // Expired and non-youtube cookies are dropped; the most-specific host
        // wins for duplicate names; output is sorted by cookie name.
        XCTAssertEqual(
            YouTubeAuth.cookieHeader(from: cookies, now: now),
            "HSID=hsid-youtube; PREF=f1=1; SAPISID=music-sapisid"
        )
        XCTAssertEqual(YouTubeAuth.sapisidValue(from: cookies, now: now), "music-sapisid")

        // Once the music host cookie expires the root domain cookie wins.
        let later = future.addingTimeInterval(1)
        XCTAssertEqual(
            YouTubeAuth.cookieHeader(from: cookies, now: later),
            "HSID=hsid-youtube; PREF=f1=1; SAPISID=root-sapisid"
        )
        XCTAssertEqual(YouTubeAuth.sapisidValue(from: cookies, now: later), "root-sapisid")

        // Once every SAPISID expired only the session cookies remain and
        // there is no sapisid to sign requests with.
        let afterAll = future.addingTimeInterval(3601)
        XCTAssertEqual(YouTubeAuth.cookieHeader(from: cookies, now: afterAll), "HSID=hsid-youtube; PREF=f1=1")
        XCTAssertNil(YouTubeAuth.sapisidValue(from: cookies, now: afterAll))

        // __Secure-3PAPISID is the fallback when SAPISID is absent or expired.
        let fallback: [YouTubeAuth.Cookie] = [
            YouTubeAuth.Cookie(name: "__Secure-3PAPISID", value: "papisid", domain: ".youtube.com", path: "/", expiresAt: future, secure: true),
            YouTubeAuth.Cookie(name: "SAPISID", value: "expired", domain: ".youtube.com", path: "/", expiresAt: now.addingTimeInterval(-1), secure: true)
        ]
        XCTAssertEqual(YouTubeAuth.sapisidValue(from: fallback, now: now), "papisid")
        XCTAssertEqual(YouTubeAuth.cookieHeader(from: fallback, now: now), "__Secure-3PAPISID=papisid")

        // A google.com-only SAPISID is never sent to YouTube.
        let googleOnly: [YouTubeAuth.Cookie] = [
            YouTubeAuth.Cookie(name: "SAPISID", value: "google-sapisid", domain: ".google.com", path: "/", expiresAt: future, secure: true)
        ]
        XCTAssertNil(YouTubeAuth.sapisidValue(from: googleOnly, now: now))
        XCTAssertEqual(YouTubeAuth.cookieHeader(from: googleOnly, now: now), "")

        // The instance helpers use the stored cookies (session cookies never
        // expire, so this stays valid against the real clock).
        let auth = YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(name: "SAPISID", value: "live-sapisid", domain: ".youtube.com", path: "/", expiresAt: nil, secure: true),
                YouTubeAuth.Cookie(name: "PREF", value: "f6=400", domain: ".youtube.com", path: "/", expiresAt: nil, secure: false)
            ],
            updatedAt: now
        )
        XCTAssertEqual(auth.sapisid, "live-sapisid")
        XCTAssertEqual(auth.cookieHeader(), "PREF=f6=400; SAPISID=live-sapisid")
    }

    func testCookieHeaderIgnoresNonMusicYouTubeHostsForPrecedence() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let future = now.addingTimeInterval(3600)
        let cookies: [YouTubeAuth.Cookie] = [
            YouTubeAuth.Cookie(name: "SAPISID", value: "www-sapisid", domain: "www.youtube.com", path: "/", expiresAt: future, secure: true),
            YouTubeAuth.Cookie(name: "SAPISID", value: "m-sapisid", domain: "m.youtube.com", path: "/", expiresAt: future, secure: true),
            YouTubeAuth.Cookie(name: "SAPISID", value: "root-sapisid", domain: ".youtube.com", path: "/", expiresAt: future, secure: true)
        ]

        // A www/m.youtube.com cookie is never sent to music.youtube.com and
        // cannot shadow the .youtube.com cookie even though its host is longer.
        XCTAssertEqual(YouTubeAuth.sapisidValue(from: cookies, now: now), "root-sapisid")
        XCTAssertEqual(YouTubeAuth.cookieHeader(from: cookies, now: now), "SAPISID=root-sapisid")

        // Cookies scoped only to www/m.youtube.com are ignored entirely.
        XCTAssertNil(YouTubeAuth.sapisidValue(from: [cookies[0], cookies[1]], now: now))
        XCTAssertEqual(YouTubeAuth.cookieHeader(from: [cookies[0], cookies[1]], now: now), "")

        // music.youtube.com still wins over .youtube.com.
        let withMusic = cookies + [
            YouTubeAuth.Cookie(name: "SAPISID", value: "music-sapisid", domain: "music.youtube.com", path: "/", expiresAt: future, secure: true)
        ]
        XCTAssertEqual(YouTubeAuth.sapisidValue(from: withMusic, now: now), "music-sapisid")
        XCTAssertEqual(YouTubeAuth.cookieHeader(from: withMusic, now: now), "SAPISID=music-sapisid")
    }

    func testAuthJSONRoundTripAndHTTPCookieSnapshot() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expiry = Date(timeIntervalSince1970: 4_000_000_000)
        let auth = YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(name: "SAPISID", value: "sapisid-value", domain: ".youtube.com", path: "/", expiresAt: expiry, secure: true),
                YouTubeAuth.Cookie(name: "NID", value: "nid-value", domain: ".google.com", path: "/", expiresAt: nil, secure: false)
            ],
            accountName: "Neon Listener",
            email: "neon@example.com",
            channelID: "UCchannel1",
            updatedAt: now
        )

        let data = try JSONEncoder().encode(auth)
        let decoded = try JSONDecoder().decode(YouTubeAuth.self, from: data)
        XCTAssertEqual(decoded, auth)
        XCTAssertEqual(decoded.sapisid, "sapisid-value")
        XCTAssertEqual(decoded.cookieHeader(now: now.addingTimeInterval(10)), "SAPISID=sapisid-value")
        // google.com cookies stay in the snapshot but are never sent to YouTube.
        XCTAssertEqual(decoded.cookies.count, 2)

        // HTTPCookie → YouTubeAuth snapshot. HTTPCookie clamps far-future
        // expiries (CFNetwork caps cookie lifetime at ~400 days), so the
        // snapshot check uses a near-term expiry.
        let cookieExpiry = now.addingTimeInterval(3600)
        let sapisid = try makeHTTPCookie(name: "SAPISID", value: "http-sapisid", domain: ".youtube.com", expires: cookieExpiry, secure: true)
        let google = try makeHTTPCookie(name: "SID", value: "google-sid", domain: ".google.com")
        let other = try makeHTTPCookie(name: "tracker", value: "x", domain: ".example.com")
        let account = YouTubeAccountMenu(
            accountName: "Neon Listener",
            email: "neon@example.com",
            channelHandle: "@neon",
            channelID: "UCchannel1"
        )
        let snapshot = YouTubeAuth.auth(from: [other, google, sapisid], account: account, now: now)
        XCTAssertEqual(snapshot.cookies.map { $0.name }, ["SID", "SAPISID"])
        XCTAssertEqual(snapshot.cookies.map { $0.domain }, [".google.com", ".youtube.com"])
        XCTAssertEqual(snapshot.cookies.first(where: { $0.name == "SAPISID" })?.secure, true)
        let storedExpiry = try XCTUnwrap(snapshot.cookies.first(where: { $0.name == "SAPISID" })?.expiresAt)
        XCTAssertEqual(storedExpiry.timeIntervalSince1970, cookieExpiry.timeIntervalSince1970, accuracy: 1)
        XCTAssertNil(snapshot.cookies.first(where: { $0.name == "SID" })?.expiresAt)
        XCTAssertEqual(snapshot.accountName, "Neon Listener")
        XCTAssertEqual(snapshot.email, "neon@example.com")
        XCTAssertEqual(snapshot.channelID, "UCchannel1")
        XCTAssertEqual(snapshot.updatedAt, now)
        XCTAssertEqual(YouTubeAuth.sapisidValue(from: snapshot.cookies, now: now), "http-sapisid")
        XCTAssertEqual(snapshot.cookieHeader(now: now), "SAPISID=http-sapisid")

        // Missing account name falls back to the channel handle; a missing
        // account leaves all account fields nil.
        let handleOnly = YouTubeAuth.auth(from: [sapisid], account: YouTubeAccountMenu(channelHandle: "@neon"), now: now)
        XCTAssertEqual(handleOnly.accountName, "@neon")
        XCTAssertNil(handleOnly.email)
        XCTAssertNil(handleOnly.channelID)
        let noAccount = YouTubeAuth.auth(from: [sapisid], account: nil, now: now)
        XCTAssertNil(noAccount.accountName)
        XCTAssertNil(noAccount.email)
        XCTAssertNil(noAccount.channelID)
        XCTAssertEqual(noAccount.cookies.count, 1)
    }

    // MARK: - Auth: account menu

    func testAccountMenuParsing() throws {
        let root = try parseJSON(YTFIxture.accountMenuResponse)
        let menu = YouTubeParser.accountMenu(from: root)
        XCTAssertEqual(menu.accountName, "Neon Listener")
        XCTAssertEqual(menu.email, "neon@example.com")
        XCTAssertEqual(menu.channelHandle, "@neon")
        XCTAssertEqual(menu.channelID, "UCchannel1")

        // Tolerant: empty response yields an empty menu.
        XCTAssertEqual(YouTubeParser.accountMenu(from: [String: Any]()), YouTubeAccountMenu())

        // simpleText fields parse; a non-UC browseId is not a channel id.
        let partial = try parseJSON(#"{"activeAccountHeaderRenderer": {"accountName": {"simpleText": "Only Name"}, "browseId": "MPREb_album"}}"#)
        let tolerant = YouTubeParser.accountMenu(from: partial)
        XCTAssertEqual(tolerant.accountName, "Only Name")
        XCTAssertNil(tolerant.channelID)
        XCTAssertNil(tolerant.email)
        XCTAssertNil(tolerant.channelHandle)

        // A blank name is treated as missing.
        let blank = try parseJSON(#"{"activeAccountHeaderRenderer": {"accountName": {"simpleText": "   "}}}"#)
        XCTAssertNil(YouTubeParser.accountMenu(from: blank).accountName)
    }

    func testAccountMenuStatusClassificationAndBlockedOutcome() async throws {
        // 401 is a rejected cookie; 403 is a blocked request (bot/network
        // gate) and must never clear cookies; 2xx is ok; anything else is
        // adopted without account details.
        XCTAssertEqual(YouTubeAuthController.classifyAccountMenuStatus(200), .ok)
        XCTAssertEqual(YouTubeAuthController.classifyAccountMenuStatus(204), .ok)
        XCTAssertEqual(YouTubeAuthController.classifyAccountMenuStatus(401), .rejected)
        XCTAssertEqual(YouTubeAuthController.classifyAccountMenuStatus(403), .blocked)
        XCTAssertEqual(YouTubeAuthController.classifyAccountMenuStatus(404), .unavailable)
        XCTAssertEqual(YouTubeAuthController.classifyAccountMenuStatus(500), .unavailable)

        let settings = try makeSettings()
        let session = makeStubbedSession()
        let controller = await MainActor.run {
            YouTubeAuthController(settings: settings, session: session)
        }
        let auth = makeTestAuth()
        let log = YTRequestLog()

        // 403 account_menu with cookies set: the proof outcome is `.blocked`,
        // not `.rejected`, so sign-in keeps the cookies and throws .http(403).
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 403, body: "{}")
        }
        let blocked = try await controller.fetchAccountMenu(auth: auth)
        XCTAssertEqual(blocked, .blocked)
        XCTAssertNotEqual(blocked, .rejected)
        let blockedRequest = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(blockedRequest.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
        XCTAssertTrue((blockedRequest.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("SAPISIDHASH "))

        // 401 account_menu stays `.rejected` (clear cookies + reload).
        YTStubURLProtocol.handler = { _ in self.stub(status: 401, body: "{}") }
        let rejected = try await controller.fetchAccountMenu(auth: auth)
        XCTAssertEqual(rejected, .rejected)

        // A readable 2xx answer yields the parsed account menu.
        YTStubURLProtocol.handler = { _ in self.stub(body: YTFIxture.accountMenuResponse) }
        let success = try await controller.fetchAccountMenu(auth: auth)
        XCTAssertEqual(success, .success(YouTubeAccountMenu(
            accountName: "Neon Listener",
            email: "neon@example.com",
            channelHandle: "@neon",
            channelID: "UCchannel1"
        )))

        // Any other status is `.unavailable` so sign-in adopts the cookies.
        YTStubURLProtocol.handler = { _ in self.stub(status: 500, body: "{}") }
        let unavailable = try await controller.fetchAccountMenu(auth: auth)
        XCTAssertEqual(unavailable, .unavailable)
    }

    // MARK: - Auth: client headers and rejection

    func testAuthenticatedPostSendsCookieAuthorizationAndVisitorID() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings, "CgtSeededVisitor")
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: #"{"ok": true}"#)
        }
        let clock = YTClock(Date(timeIntervalSince1970: 1_700_000_000))
        let expiry = clock.now.addingTimeInterval(86_400)
        let auth = YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(name: "SAPISID", value: "TEST_SAPISID", domain: ".youtube.com", path: "/", expiresAt: expiry, secure: true),
                YouTubeAuth.Cookie(name: "PREF", value: "f1=1", domain: ".youtube.com", path: "/", expiresAt: nil, secure: false),
                YouTubeAuth.Cookie(name: "SID", value: "google-sid", domain: ".google.com", path: "/", expiresAt: nil, secure: true)
            ],
            accountName: "Neon Listener",
            email: "neon@example.com",
            channelID: "UCchannel1",
            updatedAt: clock.now
        )
        let client = YouTubeClient(
            settings: settings,
            session: makeStubbedSession(),
            retryDelays: [],
            now: { clock.now },
            auth: { auth }
        )
        let root = try await client.post("browse", body: ["browseId": "VLLM"], client: .webRemix, authenticated: true)
        XCTAssertEqual(root["ok"] as? Bool, true)

        let request = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Authorization"),
            "SAPISIDHASH 1700000000_71310cf19f96316399a5d529250337b88ddb02c4"
        )
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "CgtSeededVisitor")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Name"), "67")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Origin"), "https://music.youtube.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://music.youtube.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://music.youtube.com/")

        // Non-authenticated calls carry the session too (personalized home).
        log.reset()
        _ = try await client.post("browse", body: ["browseId": "FEmusic_home"])
        let publicRequest = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(publicRequest.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
        XCTAssertEqual(
            publicRequest.value(forHTTPHeaderField: "Authorization"),
            "SAPISIDHASH 1700000000_71310cf19f96316399a5d529250337b88ddb02c4"
        )
    }

    func testAuthenticatedPostWithoutSessionThrowsSignInRequiredWithoutNetwork() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }

        // No auth closure at all.
        let guest = YouTubeClient(settings: settings, session: makeStubbedSession(), retryDelays: [])
        await expectProviderError(.signInRequired) {
            _ = try await guest.post("browse", body: ["browseId": "VLLM"], client: .webRemix, authenticated: true)
        }

        // Auth without a SAPISID cookie is not a usable session.
        let noSapisid = YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(name: "PREF", value: "f1=1", domain: ".youtube.com", path: "/", expiresAt: nil, secure: false)
            ],
            updatedAt: Date()
        )
        let broken = YouTubeClient(settings: settings, session: makeStubbedSession(), retryDelays: [], auth: { noSapisid })
        await expectProviderError(.signInRequired) {
            _ = try await broken.post("like/like", body: [:], client: .webRemix, authenticated: true)
        }

        // An expired SAPISID is ignored as well.
        let expired = YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(
                    name: "SAPISID",
                    value: "old",
                    domain: ".youtube.com",
                    path: "/",
                    expiresAt: Date().addingTimeInterval(-60),
                    secure: true
                )
            ],
            updatedAt: Date()
        )
        let stale = YouTubeClient(settings: settings, session: makeStubbedSession(), retryDelays: [], auth: { expired })
        await expectProviderError(.signInRequired) {
            _ = try await stale.post("like/like", body: [:], client: .webRemix, authenticated: true)
        }
        XCTAssertEqual(log.count(), 0)

        // A non-authenticated call without a session still works as guest.
        _ = try await guest.post("browse", body: ["browseId": "FEmusic_home"])
        XCTAssertEqual(log.count(), 1)
        XCTAssertNil(log.snapshot().first?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(log.snapshot().first?.value(forHTTPHeaderField: "Authorization"))
    }

    func testAuthenticated401CallsOnAuthRejectedAndThrowsSignInRequired() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 401, body: "{}")
        }
        let counter = YTCounter()
        let auth = makeTestAuth()
        let client = YouTubeClient(
            settings: settings,
            session: makeStubbedSession(),
            retryDelays: [],
            auth: { auth },
            onAuthRejected: { _ = counter.next() }
        )
        await expectProviderError(.signInRequired) {
            _ = try await client.post("browse", body: ["browseId": "VLLM"], client: .webRemix, authenticated: true)
        }
        XCTAssertEqual(counter.current(), 1)

        // 401 without a session keeps the plain HTTP mapping.
        let guest = YouTubeClient(settings: settings, session: makeStubbedSession(), retryDelays: [])
        await expectProviderError(.http(401)) {
            _ = try await guest.post("browse", body: ["browseId": "x"], client: .webRemix)
        }
        XCTAssertEqual(counter.current(), 1)

        // 403 is also YouTube's bot-gate answer: not treated as a rejected
        // session, mapped to .http(403).
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 403, body: "{}")
        }
        await expectProviderError(.http(403)) {
            _ = try await client.post("browse", body: ["browseId": "VLLM"], client: .webRemix, authenticated: true)
        }
        XCTAssertEqual(counter.current(), 1)
    }

    func testLoginSupportedGatingOnSessionHeaders() {
        XCTAssertTrue(YTClientConfig.webRemix.loginSupported)
        for config in YTClientConfig.streamClients {
            XCTAssertFalse(config.loginSupported, config.key)
        }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let auth = YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(name: "SAPISID", value: "TEST_SAPISID", domain: ".youtube.com", path: "/", expiresAt: now.addingTimeInterval(86_400), secure: true),
                YouTubeAuth.Cookie(name: "PREF", value: "f1=1", domain: ".youtube.com", path: "/", expiresAt: nil, secure: false)
            ],
            updatedAt: now
        )
        let url = URL(string: "https://music.youtube.com/youtubei/v1/player?prettyPrint=false")!

        // Player clients never carry Cookie or Authorization, even signed in.
        for config in YTClientConfig.streamClients {
            var request = URLRequest(url: url)
            YouTubeClient.applyHeaders(to: &request, client: config, visitorData: "CgtSeededVisitor", auth: auth, now: now)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"), config.key)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), config.key)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Name"), config.id)
        }

        // WEB_REMIX still sends both headers.
        var web = URLRequest(url: url)
        YouTubeClient.applyHeaders(to: &web, client: .webRemix, visitorData: "CgtSeededVisitor", auth: auth, now: now)
        XCTAssertEqual(web.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
        XCTAssertEqual(
            web.value(forHTTPHeaderField: "Authorization"),
            "SAPISIDHASH 1700000000_71310cf19f96316399a5d529250337b88ddb02c4"
        )
    }

    func testPlayerRequest401DoesNotCallOnAuthRejected() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 401, body: "{}")
        }
        let counter = YTCounter()
        let auth = makeTestAuth()
        let client = YouTubeClient(
            settings: settings,
            session: makeStubbedSession(),
            retryDelays: [],
            auth: { auth },
            onAuthRejected: { _ = counter.next() }
        )

        // Player clients are not loginSupported: no session headers are sent,
        // and a 401 stays `.http(401)` without signing the user out.
        for config in YTClientConfig.streamClients {
            await expectProviderError(.http(401)) {
                _ = try await client.post("player", body: ["videoId": "vid123"], client: config)
            }
        }
        XCTAssertEqual(counter.current(), 0)
        XCTAssertEqual(log.count(), 3)
        for request in log.snapshot() {
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }

        // The same 401 on WEB_REMIX (loginSupported) still reports rejection.
        await expectProviderError(.signInRequired) {
            _ = try await client.post("browse", body: ["browseId": "VLLM"], client: .webRemix, authenticated: true)
        }
        XCTAssertEqual(counter.current(), 1)
        let webRequest = try XCTUnwrap(log.snapshot().last)
        XCTAssertEqual(webRequest.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
        XCTAssertTrue((webRequest.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("SAPISIDHASH "))
    }

    func testClientAccountMenuAndBrowseMore() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/youtubei/v1/account/account_menu" {
                return self.stub(body: YTFIxture.accountMenuResponse)
            }
            return self.stub(body: #"{"ok": true}"#)
        }
        let auth = makeTestAuth()
        let client = YouTubeClient(
            settings: settings,
            session: makeStubbedSession(),
            retryDelays: [],
            auth: { auth }
        )

        let menu = try await client.accountMenu()
        XCTAssertEqual(menu.accountName, "Neon Listener")
        XCTAssertEqual(menu.email, "neon@example.com")
        XCTAssertEqual(menu.channelHandle, "@neon")
        XCTAssertEqual(menu.channelID, "UCchannel1")
        let menuIndex = log.count() - 1
        let menuRequest = try XCTUnwrap(log.snapshot().last)
        XCTAssertEqual(menuRequest.url?.path, "/youtubei/v1/account/account_menu")
        XCTAssertEqual(queryItems(of: menuRequest.url)["prettyPrint"], "false")
        XCTAssertEqual(menuRequest.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
        XCTAssertTrue((menuRequest.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("SAPISIDHASH "))
        XCTAssertEqual(clientContext(log.bodyObject(at: menuIndex))["clientName"] as? String, "WEB_REMIX")

        let root = try await client.browseMore("TOK+EN/1=")
        XCTAssertEqual(root["ok"] as? Bool, true)
        let moreRequest = try XCTUnwrap(log.snapshot().last)
        XCTAssertEqual(moreRequest.url?.path, "/youtubei/v1/browse")
        XCTAssertEqual(moreRequest.httpMethod, "POST")
        let moreQuery = queryItems(of: moreRequest.url)
        XCTAssertEqual(moreQuery["ctoken"], "TOK+EN/1=")
        XCTAssertEqual(moreQuery["continuation"], "TOK+EN/1=")
        XCTAssertEqual(moreQuery["type"], "next")
        XCTAssertEqual(moreQuery["prettyPrint"], "false")
        XCTAssertTrue(moreRequest.url?.absoluteString.contains("ctoken=TOK%2BEN%2F1%3D") == true)
        let moreBody = log.bodyObject(at: log.count() - 1)
        XCTAssertNil(moreBody["browseId"])
        XCTAssertNotNil(moreBody["context"])
        XCTAssertEqual(moreRequest.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
    }

    // MARK: - Provider: library / rate / personalized home

    func testProviderLibrarySignedInFollowsContinuationsAndGrids() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            guard url.path == "/youtubei/v1/browse" else { return self.stub(status: 404, body: "{}") }
            if let ctoken = self.queryItems(of: url)["ctoken"] {
                switch ctoken {
                case "LIKED_MORE": return self.stub(body: YTFIxture.likedPage2)
                case "PL_MORE": return self.stub(body: YTFIxture.playlistsMorePage)
                default: return self.stub(status: 404, body: "{}")
                }
            }
            let browseID = log.lastBodyObject()["browseId"] as? String ?? ""
            switch browseID {
            case "VLLM": return self.stub(body: YTFIxture.likedPage1)
            case "FEmusic_liked_playlists": return self.stub(body: YTFIxture.playlistsGridPage)
            case "FEmusic_liked_albums": return self.stub(body: YTFIxture.albumsGridPage)
            case "FEmusic_library_corpus_track_artists": return self.stub(body: YTFIxture.artistsGridPage)
            default: return self.stub(status: 404, body: "{}")
            }
        }
        let auth = makeTestAuth()
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })
        let snapshot = try await provider.library()

        XCTAssertEqual(snapshot.likedTracks.map { $0.id }, ["liked1", "liked2"])
        XCTAssertEqual(snapshot.likedTracks.map { $0.title }, ["Liked One", "Liked Two"])
        XCTAssertEqual(snapshot.likedTracks.first?.artists ?? [], ["Neon Artist"])
        XCTAssertEqual(snapshot.likedTracks.first?.artistID, "UCartist1")
        XCTAssertEqual(snapshot.likedTracks.first?.duration ?? 0, 180, accuracy: 0.0001)
        XCTAssertEqual(snapshot.likedTracks.first?.source, .youtube)
        XCTAssertEqual(snapshot.playlists.map { $0.id }, ["VLPLliked1", "VLPLliked2"])
        XCTAssertEqual(snapshot.playlists.first?.kind, .playlist)
        XCTAssertEqual(snapshot.playlists.first?.title, "Liked Mix")
        XCTAssertEqual(snapshot.albums.map { $0.id }, ["MPREb_saved"])
        XCTAssertEqual(snapshot.albums.first?.kind, .album)
        XCTAssertEqual(snapshot.albums.first?.title, "Saved Album")
        XCTAssertEqual(snapshot.artists.map { $0.id }, ["UCartist1"])
        XCTAssertEqual(snapshot.artists.first?.kind, .artist)
        XCTAssertEqual(snapshot.artists.first?.title, "Neon Artist")

        let requests = log.snapshot()
        // VLLM + liked continuation + 3 grids + playlists continuation.
        XCTAssertEqual(requests.count, 6)
        for (index, request) in requests.enumerated() {
            XCTAssertEqual(request.url?.path, "/youtubei/v1/browse")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
            XCTAssertTrue((request.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("SAPISIDHASH "))
            XCTAssertEqual(clientContext(log.bodyObject(at: index))["clientName"] as? String, "WEB_REMIX")
        }
        XCTAssertEqual(log.bodyObject(at: 0)["browseId"] as? String, "VLLM")
        let likedMoreQuery = queryItems(of: requests[1].url)
        XCTAssertEqual(likedMoreQuery["ctoken"], "LIKED_MORE")
        XCTAssertEqual(likedMoreQuery["continuation"], "LIKED_MORE")
        XCTAssertEqual(likedMoreQuery["type"], "next")
        XCTAssertNil(log.bodyObject(at: 1)["browseId"])
        XCTAssertEqual(log.bodyObject(at: 2)["browseId"] as? String, "FEmusic_liked_playlists")
        XCTAssertEqual(queryItems(of: requests[3].url)["ctoken"], "PL_MORE")
        XCTAssertNil(log.bodyObject(at: 3)["browseId"])
        XCTAssertEqual(log.bodyObject(at: 4)["browseId"] as? String, "FEmusic_liked_albums")
        XCTAssertEqual(log.bodyObject(at: 5)["browseId"] as? String, "FEmusic_library_corpus_track_artists")
    }

    func testProviderLibraryGridFailureIsTolerated() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            guard url.path == "/youtubei/v1/browse" else { return self.stub(status: 404, body: "{}") }
            let browseID = log.lastBodyObject()["browseId"] as? String ?? ""
            switch browseID {
            case "VLLM": return self.stub(body: YTFIxture.likedPage2)
            case "FEmusic_liked_playlists": return self.stub(body: YTFIxture.playlistsMorePage)
            default: return self.stub(status: 500, body: "boom")
            }
        }
        let auth = makeTestAuth()
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })
        // Liked tracks exist and the albums/artists grids fail (500 → .offline):
        // a failing grid is tolerated and left empty; the rest of the snapshot
        // still loads.
        let snapshot = try await provider.library()
        XCTAssertEqual(snapshot.likedTracks.map { $0.id }, ["liked2"])
        XCTAssertEqual(snapshot.playlists.map { $0.id }, ["VLPLliked2"])
        XCTAssertTrue(snapshot.albums.isEmpty)
        XCTAssertTrue(snapshot.artists.isEmpty)
        let browseIDs = (0..<log.count()).map { log.bodyObject(at: $0)["browseId"] as? String ?? "" }
        XCTAssertEqual(browseIDs, [
            "VLLM",
            "FEmusic_liked_playlists",
            "FEmusic_liked_albums",
            "FEmusic_library_corpus_track_artists"
        ])
    }

    func testProviderLibraryStopsOnRepeatedContinuationToken() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            guard url.path == "/youtubei/v1/browse" else { return self.stub(status: 404, body: "{}") }
            if self.queryItems(of: url)["ctoken"] == "LOOP" {
                return self.stub(body: YTFIxture.likedLoopMorePage)
            }
            switch log.lastBodyObject()["browseId"] as? String ?? "" {
            case "VLLM": return self.stub(body: YTFIxture.likedLoopFirstPage)
            default: return self.stub(body: "{}")
            }
        }
        let auth = makeTestAuth()
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })
        let snapshot = try await provider.library()

        XCTAssertEqual(snapshot.likedTracks.map { $0.id }, ["loop1", "loop2"])
        XCTAssertTrue(snapshot.playlists.isEmpty)
        XCTAssertTrue(snapshot.albums.isEmpty)
        XCTAssertTrue(snapshot.artists.isEmpty)
        // VLLM + one LOOP continuation + three empty grids.
        XCTAssertEqual(log.count(), 5)
        let requests = log.snapshot()
        let tokens = requests.map { self.queryItems(of: $0.url)["ctoken"] ?? "" }
        XCTAssertEqual(tokens, ["", "LOOP", "", "", ""])
    }

    func testProviderRateSendsLikeEndpointsWithVideoTarget() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let auth = makeTestAuth()
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })

        try await provider.rate(trackID: "vid123", rating: .liked)
        try await provider.rate(trackID: "vid123", rating: .disliked)
        try await provider.rate(trackID: "vid123", rating: .none)

        XCTAssertEqual(log.urls().map { $0.path }, [
            "/youtubei/v1/like/like",
            "/youtubei/v1/like/dislike",
            "/youtubei/v1/like/removelike"
        ])
        let requests = log.snapshot()
        for index in 0..<requests.count {
            let request = requests[index]
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(queryItems(of: request.url)["prettyPrint"], "false")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
            XCTAssertTrue((request.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("SAPISIDHASH "))
            let body = log.bodyObject(at: index)
            let target = try XCTUnwrap(body["target"] as? [String: Any])
            XCTAssertEqual(target["videoId"] as? String, "vid123")
            XCTAssertEqual(target.count, 1)
            XCTAssertEqual(clientContext(body)["clientName"] as? String, "WEB_REMIX")
        }

        // An empty videoID is rejected before any network call.
        await expectProviderError(.notFound) {
            try await provider.rate(trackID: "   ", rating: .liked)
        }
        XCTAssertEqual(log.count(), 3)
    }

    func testProviderHomeSignedInSendsSessionCookies() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: YTFIxture.homeResponse)
        }
        let auth = makeTestAuth()
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })
        let shelves = try await provider.home()
        XCTAssertEqual(shelves.map { $0.title }, ["Quick picks", "Recommended albums"])

        let request = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "PREF=f1=1; SAPISID=TEST_SAPISID")
        XCTAssertTrue((request.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("SAPISIDHASH "))
        XCTAssertEqual(clientContext(log.bodyObject(at: 0))["clientName"] as? String, "WEB_REMIX")
        XCTAssertEqual(log.bodyObject(at: 0)["browseId"] as? String, "FEmusic_home")
    }

    // MARK: - Auth: cookie detection and controller

    func testSapisidCookieSelectionAndDomainPredicates() throws {
        let now = Date()
        let future = now.addingTimeInterval(3600)
        let sapisid = try makeHTTPCookie(name: "SAPISID", value: "yt-sapisid", domain: ".youtube.com", expires: future)
        let newerSapisid = try makeHTTPCookie(
            name: "SAPISID",
            value: "newer-sapisid",
            domain: ".youtube.com",
            expires: future.addingTimeInterval(3600)
        )
        let papisid = try makeHTTPCookie(name: "__Secure-3PAPISID", value: "yt-papisid", domain: ".youtube.com", expires: future)
        let googleOnly = try makeHTTPCookie(name: "SAPISID", value: "google-sapisid", domain: ".google.com", expires: future)
        let other = try makeHTTPCookie(name: "SAPISID", value: "other-sapisid", domain: ".example.com", expires: future)

        // SAPISID beats __Secure-3PAPISID regardless of order.
        XCTAssertEqual(YouTubeAuthController.sapisidCookie(from: [papisid, sapisid], now: now)?.value, "yt-sapisid")
        XCTAssertEqual(YouTubeAuthController.sapisidCookie(from: [sapisid, papisid], now: now)?.value, "yt-sapisid")
        // __Secure-3PAPISID is adopted when SAPISID is absent.
        XCTAssertEqual(YouTubeAuthController.sapisidCookie(from: [papisid], now: now)?.value, "yt-papisid")
        // Same name: the later expiry wins.
        XCTAssertEqual(YouTubeAuthController.sapisidCookie(from: [sapisid, newerSapisid], now: now)?.value, "newer-sapisid")
        XCTAssertEqual(YouTubeAuthController.sapisidCookie(from: [newerSapisid, sapisid], now: now)?.value, "newer-sapisid")
        // Only youtube.com cookies count; google.com alone is not enough.
        XCTAssertNil(YouTubeAuthController.sapisidCookie(from: [googleOnly, other], now: now))
        // Expired cookies are ignored at the check time.
        XCTAssertNil(YouTubeAuthController.sapisidCookie(from: [sapisid, papisid], now: now.addingTimeInterval(7200)))

        XCTAssertTrue(YouTubeAuthController.isYouTubeCookieDomain(".youtube.com"))
        XCTAssertTrue(YouTubeAuthController.isYouTubeCookieDomain("music.youtube.com"))
        XCTAssertFalse(YouTubeAuthController.isYouTubeCookieDomain("notyoutube.com"))
        XCTAssertTrue(YouTubeAuthController.isGoogleCookieDomain(".google.com"))
        XCTAssertTrue(YouTubeAuthController.isGoogleCookieDomain("accounts.google.com"))
        XCTAssertFalse(YouTubeAuthController.isGoogleCookieDomain("google.example.com"))
    }

    func testYouTubeAuthControllerAdoptPersistSignOutAndHandleRejected() async throws {
        let settings = try makeSettings()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let auth = YouTubeAuth(
            cookies: [
                YouTubeAuth.Cookie(
                    name: "SAPISID",
                    value: "TEST_SAPISID",
                    domain: ".youtube.com",
                    path: "/",
                    expiresAt: Date(timeIntervalSince1970: 4_000_000_000),
                    secure: true
                )
            ],
            accountName: "Neon Listener",
            email: "neon@example.com",
            channelID: "UCchannel1",
            updatedAt: now
        )
        let emailOnly = YouTubeAuth(
            cookies: auth.cookies,
            accountName: nil,
            email: "only@example.com",
            channelID: nil,
            updatedAt: now
        )

        // Missing / non-JSON rows load as signed out.
        XCTAssertNil(YouTubeAuthController.loadAuth(from: settings))
        try settings.set("not-json", for: "youtube_auth")
        XCTAssertNil(YouTubeAuthController.loadAuth(from: settings))
        try settings.set(nil, for: "youtube_auth")
        XCTAssertEqual(YouTubeAuthController.settingsKey, "youtube_auth")

        await MainActor.run {
            let controller = YouTubeAuthController(settings: settings)
            XCTAssertNil(controller.auth)
            XCTAssertFalse(controller.isSignedIn)
            XCTAssertNil(controller.displayName)
            XCTAssertNil(controller.currentAuth())

            controller.adopt(auth)
            XCTAssertEqual(controller.auth, auth)
            XCTAssertTrue(controller.isSignedIn)
            XCTAssertEqual(controller.displayName, "Neon Listener")
            XCTAssertEqual(controller.currentAuth(), auth)
            XCTAssertNotNil(settings.string("youtube_auth"))

            // A fresh controller restores the persisted blob.
            let restored = YouTubeAuthController(settings: settings)
            XCTAssertEqual(restored.auth, auth)
            XCTAssertEqual(restored.currentAuth(), auth)
            XCTAssertEqual(restored.displayName, "Neon Listener")

            // persist writes through and updates state; displayName falls back
            // to email when there is no account name.
            restored.persist(emailOnly)
            XCTAssertEqual(restored.auth, emailOnly)
            XCTAssertEqual(restored.displayName, "only@example.com")
            XCTAssertEqual(YouTubeAuthController(settings: settings).auth, emailOnly)

            // handleRejected clears state and the settings row.
            restored.handleRejected()
            XCTAssertNil(restored.auth)
            XCTAssertFalse(restored.isSignedIn)
            XCTAssertNil(restored.displayName)
            XCTAssertNil(settings.string("youtube_auth"))
            XCTAssertNil(YouTubeAuthController(settings: settings).auth)

            // signOut also clears state and the settings row.
            restored.adopt(auth)
            restored.signOut()
            XCTAssertNil(restored.auth)
            XCTAssertFalse(restored.isSignedIn)
            XCTAssertNil(settings.string("youtube_auth"))
            XCTAssertNil(YouTubeAuthController(settings: settings).auth)
        }
    }

    // MARK: - Pass 8: parser lyrics/suggestions/setVideoID

    func testParserTimedPlainLyricsSuggestionsAndSetVideoID() throws {
        let timedRoot = try parseJSON("""
        {
          "contents": {
            "a": {"text": "Line one", "timeMs": 1234},
            "b": {"lyricLine": "Line zero", "timeMs": "0"},
            "c": {"text": "No time"},
            "d": {"lyricLine": "Second", "timeMs": "2500"}
          }
        }
        """)
        let timed = YouTubeParser.timedLyrics(from: timedRoot)
        XCTAssertEqual(timed.map { $0.text }, ["Line one", "Line zero", "Second"])
        XCTAssertEqual(timed.map { $0.timeMS }, [1234, 0, 2500])

        let plainRoot = try parseJSON("""
        {
          "contents": {
            "shelf": {
              "musicDescriptionShelfRenderer": {
                "description": {"runs": [{"text": "First line\\r\\nSecond line\\n\\nFourth"}]}
              }
            }
          }
        }
        """)
        let plain = YouTubeParser.plainLyrics(from: plainRoot)
        XCTAssertEqual(plain.map { $0.text }, ["First line", "Second line", "", "Fourth"])
        XCTAssertTrue(plain.allSatisfy { $0.timeMS == nil })
        XCTAssertTrue(YouTubeParser.plainLyrics(from: try parseJSON("{}")).isEmpty)

        let suggestRoot = try parseJSON("""
        {
          "contents": {
            "a": {"query": "neon nights"},
            "b": {"suggestion": "neon nights"},
            "c": {"query": "midnight"},
            "d": {"suggestion": ""}
          }
        }
        """)
        XCTAssertEqual(YouTubeParser.suggestions(from: suggestRoot), ["neon nights", "midnight"])

        // Playlist rows carry their setVideoID into Track.
        let playlistRoot = try parseJSON(YTFIxture.playlistResponse)
        let page = try XCTUnwrap(YouTubeParser.playlistPage(from: playlistRoot, id: "VLPLmix"))
        XCTAssertEqual(page.tracks.map { $0.setVideoID }, ["set1", "set2"])

        // The sentinel never reaches Track.setVideoID, even on rows that are
        // not dropped by playlist filtering.
        let sentinelRoot = try parseJSON("""
        {
          "musicResponsiveListItemRenderer": {
            "playlistItemData": {"videoId": "v1", "playlistSetVideoId": "to_be_updated_by_client"},
            "flexColumns": [
              {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Sentinel Song"}]}}}
            ]
          }
        }
        """)
        let rows = YouTubeParser.trackRows(in: sentinelRoot)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].setVideoID, YouTubeParser.playlistSetSentinel)
        XCTAssertNil(rows[0].track.setVideoID)
        XCTAssertNil(YouTubeParser.tracks(from: sentinelRoot).first?.setVideoID)

        // Codable: nil setVideoID is omitted; existing JSON decodes as nil.
        let bare = Track(id: "t1", title: "Bare", source: .youtube)
        let bareData = try JSONEncoder().encode(bare)
        let bareJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: bareData) as? [String: Any])
        XCTAssertNil(bareJSON["setVideoID"])
        let legacy = """
        {"id":"t2","title":"Legacy","artists":[],"album":"","duration":0,"rating":"none","source":"youtube"}
        """
        let decodedLegacy = try JSONDecoder().decode(Track.self, from: Data(legacy.utf8))
        XCTAssertNil(decodedLegacy.setVideoID)
        let withSet = Track(id: "t3", title: "Set", source: .youtube, setVideoID: "set9")
        let roundTrip = try JSONDecoder().decode(Track.self, from: try JSONEncoder().encode(withSet))
        XCTAssertEqual(roundTrip.setVideoID, "set9")
    }

    // MARK: - Pass 8: provider playlist edits

    func testProviderPlaylistCreateAddAndRemoveWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let auth = makeTestAuth()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/playlist/create") {
                return self.stub(body: #"{"playlistId": "PLnew123"}"#)
            }
            return self.stub(body: "{}")
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })

        let created = try await provider.createPlaylist(title: "  Road Trip  ")
        XCTAssertEqual(created, "PLnew123")
        try await provider.addToPlaylist(playlistID: "VLPLnew123", trackID: "vid123")
        try await provider.removeFromPlaylist(
            playlistID: "VLPLnew123",
            trackID: "vid123",
            setVideoID: "set1"
        )

        XCTAssertEqual(log.count(), 3)
        XCTAssertEqual(log.urls().map { $0.path }, [
            "/youtubei/v1/playlist/create",
            "/youtubei/v1/browse/edit_playlist",
            "/youtubei/v1/browse/edit_playlist"
        ])
        let createBody = log.bodyObject(at: 0)
        XCTAssertEqual(createBody["title"] as? String, "Road Trip")
        XCTAssertEqual(createBody["privacyStatus"] as? String, "PRIVATE")
        XCTAssertEqual(clientContext(createBody)["clientName"] as? String, "WEB_REMIX")

        let addBody = log.bodyObject(at: 1)
        XCTAssertEqual(addBody["playlistId"] as? String, "PLnew123")
        let addActions = try XCTUnwrap(addBody["actions"] as? [[String: Any]])
        XCTAssertEqual(addActions.count, 1)
        XCTAssertEqual(addActions[0]["action"] as? String, "ACTION_ADD_VIDEO")
        XCTAssertEqual(addActions[0]["addedVideoId"] as? String, "vid123")

        let removeBody = log.bodyObject(at: 2)
        XCTAssertEqual(removeBody["playlistId"] as? String, "PLnew123")
        let removeActions = try XCTUnwrap(removeBody["actions"] as? [[String: Any]])
        XCTAssertEqual(removeActions.count, 1)
        XCTAssertEqual(removeActions[0]["action"] as? String, "ACTION_REMOVE_VIDEO")
        XCTAssertEqual(removeActions[0]["setVideoId"] as? String, "set1")
        XCTAssertEqual(removeActions[0]["removedVideoId"] as? String, "vid123")

        // Every write carries the signed-in session.
        for request in log.snapshot() {
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            XCTAssertTrue(cookie.contains("SAPISID=TEST_SAPISID"))
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
        }
    }

    func testProviderPlaylistEditStatusAndCreateErrors() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let auth = makeTestAuth()
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })

        YTStubURLProtocol.handler = { _ in self.stub(body: "{}") }
        await expectProviderError(.decoding("create_playlist: no playlistId in response")) {
            _ = try await provider.createPlaylist(title: "Empty")
        }

        YTStubURLProtocol.handler = { _ in
            self.stub(body: #"{"status": "STATUS_FAILED", "dedupeOption": "ADD_VIDEO"}"#)
        }
        do {
            try await provider.addToPlaylist(playlistID: "VLPL1", trackID: "vid1")
            XCTFail("expected duplicate error")
        } catch let error as PlaylistEditError {
            XCTAssertEqual(error, .duplicate)
            XCTAssertEqual(error.errorDescription, "This track is already in the playlist.")
        } catch {
            XCTFail("expected PlaylistEditError.duplicate, got \(error)")
        }

        YTStubURLProtocol.handler = { _ in self.stub(body: #"{"status": "STATUS_FAILED"}"#) }
        await expectProviderError(.unavailable) {
            try await provider.removeFromPlaylist(playlistID: "VLPL1", trackID: "vid1", setVideoID: "set1")
        }
    }

    func testProviderWritesRequireSignIn() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        await expectProviderError(.signInRequired) {
            _ = try await provider.createPlaylist(title: "Mix")
        }
        await expectProviderError(.signInRequired) {
            try await provider.addToPlaylist(playlistID: "VLPL1", trackID: "vid1")
        }
        await expectProviderError(.signInRequired) {
            try await provider.removeFromPlaylist(playlistID: "VLPL1", trackID: "vid1", setVideoID: "set1")
        }
        await expectProviderError(.signInRequired) {
            try await provider.setAlbumSaved(albumID: "MPREb_album1", saved: true)
        }
    }

    // MARK: - Pass 8: album saved

    func testProviderSetAlbumSavedWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let auth = makeTestAuth()
        let albumRoot = """
        {
          "contents": {
            "musicShelfRenderer": {
              "contents": [
                {"musicResponsiveListItemRenderer": {
                  "navigationEndpoint": {"browseEndpoint": {"browseId": "VLOLAK5uy_audio"}},
                  "playlistItemData": {"playlistId": "OLAK5uy_audio"}
                }}
              ]
            }
          }
        }
        """
        YTStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/youtubei/v1/browse" {
                return self.stub(body: albumRoot)
            }
            return self.stub(body: "{}")
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })

        try await provider.setAlbumSaved(albumID: "MPREb_album1", saved: true)
        XCTAssertEqual(log.count(), 2)
        XCTAssertEqual(log.urls().map { $0.path }, [
            "/youtubei/v1/browse",
            "/youtubei/v1/like/like"
        ])
        XCTAssertEqual(log.bodyObject(at: 0)["browseId"] as? String, "MPREb_album1")
        let likeTarget = try XCTUnwrap(log.bodyObject(at: 1)["target"] as? [String: Any])
        XCTAssertEqual(likeTarget["playlistId"] as? String, "OLAK5uy_audio")

        // A non-MPRE id is used directly; VL is dropped; saved=false removes.
        log.reset()
        try await provider.setAlbumSaved(albumID: "VLOLAK5uy_audio", saved: false)
        XCTAssertEqual(log.count(), 1)
        XCTAssertEqual(log.urls().map { $0.path }, ["/youtubei/v1/like/removelike"])
        let removeTarget = try XCTUnwrap(log.bodyObject(at: 0)["target"] as? [String: Any])
        XCTAssertEqual(removeTarget["playlistId"] as? String, "OLAK5uy_audio")

        // An MPRE album with no OLAK5uy_ playlist is not found.
        log.reset()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        await expectProviderError(.notFound) {
            try await provider.setAlbumSaved(albumID: "MPREb_missing", saved: true)
        }
        XCTAssertEqual(log.count(), 1)
    }

    // MARK: - Pass 8: radio

    func testProviderStartRadioWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let radioRoot = """
        {
          "contents": {
            "playlistPanelRenderer": {
              "contents": [
                {"playlistPanelVideoRenderer": {
                  "videoId": "seed",
                  "title": {"runs": [{"text": "Seed Song"}]},
                  "isVideo": true,
                  "lengthText": {"runs": [{"text": "3:00"}]}
                }},
                {"playlistPanelVideoRenderer": {
                  "videoId": "other",
                  "title": {"runs": [{"text": "Other Video"}]},
                  "isVideo": true
                }},
                {"playlistPanelVideoRenderer": {
                  "videoId": "rel1",
                  "title": {"runs": [{"text": "Related One"}]},
                  "longBylineText": {"runs": [
                    {"text": "Neon Artist", "navigationEndpoint": {"browseEndpoint": {"browseId": "UCartist1"}}}
                  ]},
                  "lengthText": {"runs": [{"text": "4:05"}]}
                }}
              ]
            }
          }
        }
        """
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: radioRoot)
        }
        // Guest provider: startRadio works signed out.
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        let tracks = try await provider.startRadio(trackID: "seed")

        XCTAssertEqual(tracks.map { $0.id }, ["seed", "rel1"])
        XCTAssertEqual(tracks[1].artists, ["Neon Artist"])
        XCTAssertEqual(log.count(), 1)
        XCTAssertEqual(log.urls().map { $0.path }, ["/youtubei/v1/next"])
        let body = log.bodyObject(at: 0)
        XCTAssertEqual(body["videoId"] as? String, "seed")
        XCTAssertEqual(body["isAudioOnly"] as? Bool, true)
        XCTAssertEqual(clientContext(body)["clientName"] as? String, "WEB_REMIX")
    }

    // MARK: - Pass 8: lyrics

    func testProviderLyricsTimedViaIOSMusicWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let nextRoot = """
        {"contents": {"musicShelfRenderer": {"contents": [
          {"musicResponsiveListItemRenderer": {
            "navigationEndpoint": {"browseEndpoint": {"browseId": "MPLY123"}},
            "lyricsBrowseId": "MPLY123"
          }}
        ]}}}
        """
        let timedRoot = """
        {
          "contents": {
            "a": {"text": "Hello", "timeMs": 1000},
            "b": {"lyricLine": "World", "timeMs": "2000"}
          }
        }
        """
        YTStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/youtubei/v1/next" {
                return self.stub(body: nextRoot)
            }
            return self.stub(body: timedRoot)
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        let lyrics = try await provider.lyrics(for: Track(id: "vid123", title: "X", source: .youtube))

        let resolved = try XCTUnwrap(lyrics)
        XCTAssertEqual(resolved.source, "YouTube Music")
        XCTAssertTrue(resolved.synced)
        XCTAssertFalse(resolved.instrumental)
        XCTAssertEqual(resolved.lines.map { $0.text }, ["Hello", "World"])
        XCTAssertEqual(resolved.lines.map { $0.timeMS }, [1000, 2000])

        XCTAssertEqual(log.count(), 2)
        XCTAssertEqual(log.urls().map { $0.path }, [
            "/youtubei/v1/next",
            "/youtubei/v1/browse"
        ])
        let nextBody = log.bodyObject(at: 0)
        XCTAssertEqual(nextBody["videoId"] as? String, "vid123")
        XCTAssertEqual(nextBody["isAudioOnly"] as? Bool, true)
        let browseRequest = log.snapshot()[1]
        XCTAssertEqual(browseRequest.value(forHTTPHeaderField: "X-YouTube-Client-Name"), "26")
        XCTAssertEqual(browseRequest.value(forHTTPHeaderField: "X-YouTube-Client-Version"), "7.01.05")
        XCTAssertEqual(log.bodyObject(at: 1)["browseId"] as? String, "MPLY123")
        XCTAssertEqual(clientContext(log.bodyObject(at: 1))["clientName"] as? String, "IOS_MUSIC")
        XCTAssertEqual(clientContext(log.bodyObject(at: 1))["osName"] as? String, "iOS")
        XCTAssertNil(browseRequest.value(forHTTPHeaderField: "Cookie"))

        // Config constants mirror Go clients.go IOS_MUSIC.
        XCTAssertEqual(YTClientConfig.iosMusic.key, "IOS_MUSIC")
        XCTAssertEqual(YTClientConfig.iosMusic.id, "26")
        XCTAssertEqual(YTClientConfig.iosMusic.deviceModel, "iPhone16,2")
        XCTAssertEqual(YTClientConfig.iosMusic.friendlyName, "iOS Music")
        XCTAssertFalse(YTClientConfig.iosMusic.loginSupported)
        XCTAssertFalse(YTClientConfig.iosMusic.signature)
    }

    func testProviderLyricsPlainFallbackAndNone() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let nextRoot = """
        {"contents": {"musicShelfRenderer": {"contents": [
          {"musicResponsiveListItemRenderer": {
            "navigationEndpoint": {"browseEndpoint": {"browseId": "MPLY999"}}
          }}
        ]}}}
        """
        let plainRoot = """
        {
          "contents": {
            "shelf": {
              "musicDescriptionShelfRenderer": {
                "description": {"runs": [{"text": "First\\r\\nSecond\\n"}]}
              }
            }
          }
        }
        """
        YTStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/youtubei/v1/next" {
                return self.stub(body: nextRoot)
            }
            let clientID = request.value(forHTTPHeaderField: "X-YouTube-Client-Name")
            if clientID == "26" {
                return self.stub(body: #"{"contents": {"a": {"text": "No timing here"}}}"#)
            }
            return self.stub(body: plainRoot)
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession())
        let lyrics = try await provider.lyrics(for: Track(id: "vid123", title: "X", source: .youtube))

        let resolved = try XCTUnwrap(lyrics)
        XCTAssertEqual(resolved.source, "YouTube Music")
        XCTAssertFalse(resolved.synced)
        XCTAssertEqual(resolved.lines.map { $0.text }, ["First", "Second", ""])
        XCTAssertEqual(log.count(), 3)
        XCTAssertEqual(log.urls().map { $0.path }, [
            "/youtubei/v1/next",
            "/youtubei/v1/browse",
            "/youtubei/v1/browse"
        ])
        XCTAssertEqual(log.snapshot()[1].value(forHTTPHeaderField: "X-YouTube-Client-Name"), "26")
        XCTAssertEqual(log.snapshot()[2].value(forHTTPHeaderField: "X-YouTube-Client-Name"), "67")
        XCTAssertEqual(log.bodyObject(at: 1)["browseId"] as? String, "MPLY999")
        XCTAssertEqual(log.bodyObject(at: 2)["browseId"] as? String, "MPLY999")

        // Both sources empty → nil.
        log.reset()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/youtubei/v1/next" {
                return self.stub(body: nextRoot)
            }
            return self.stub(body: "{}")
        }
        let none = try await provider.lyrics(for: Track(id: "vid123", title: "X", source: .youtube))
        XCTAssertNil(none)
        XCTAssertEqual(log.count(), 3)

        // No lyrics browse id → nil with only the next call.
        log.reset()
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let missing = try await provider.lyrics(for: Track(id: "vid123", title: "X", source: .youtube))
        XCTAssertNil(missing)
        XCTAssertEqual(log.count(), 1)
    }

    // MARK: - Pass 8: suggestions

    func testProviderSuggestWithStub() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let log = YTRequestLog()
        let auth = makeTestAuth()
        let suggestRoot = """
        {
          "contents": {
            "a": {"query": "neon nights"},
            "b": {"suggestion": "neon nights"},
            "c": {"suggestion": "neon artist"}
          }
        }
        """
        YTStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: suggestRoot)
        }
        let provider = try makeProvider(settings: settings, session: makeStubbedSession(), auth: { auth })

        let empty = try await provider.suggest("   ")
        XCTAssertEqual(empty, [])
        XCTAssertEqual(log.count(), 0)

        let suggestions = try await provider.suggest("  neon  ")
        XCTAssertEqual(suggestions, ["neon nights", "neon artist"])
        XCTAssertEqual(log.count(), 1)
        XCTAssertEqual(log.urls().map { $0.path }, ["/youtubei/v1/music/get_search_suggestions"])
        let body = log.bodyObject(at: 0)
        XCTAssertEqual(body["input"] as? String, "neon")
        XCTAssertEqual(clientContext(body)["clientName"] as? String, "WEB_REMIX")
        // Session still attaches when signed in even though authenticated=false.
        let cookie = log.snapshot()[0].value(forHTTPHeaderField: "Cookie") ?? ""
        XCTAssertTrue(cookie.contains("SAPISID=TEST_SAPISID"))
    }

    // MARK: - Pass 10: loudness normalization

    func testResolveStreamParsesLoudnessOnProgressiveAndHLS() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)

        // Progressive AAC stream carries playerConfig.audioConfig.loudnessDb.
        YTStubURLProtocol.handler = { _ in
            self.stub(body: self.playerResponse(
                formats: """
                {"itag": 141, "url": "https://rr1.googlevideo.com/videoplayback?itag=141&expire=1766400000", "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"", "bitrate": 256000, "audioQuality": "AUDIO_QUALITY_HIGH", "audioChannels": 2}
                """,
                loudness: "-8.5"
            ))
        }
        let provider = try makeStreamProvider(settings: settings, session: makeStubbedSession())
        let track = Track(id: "vid123", title: "Loud", source: .youtube)
        let progressive = try await provider.resolveStream(track)
        XCTAssertEqual(progressive.loudnessDB, -8.5)

        // HLS fallback also carries the parsed loudness.
        YTStubURLProtocol.handler = { _ in
            self.stub(body: self.playerResponse(
                formats: #"{"itag": 251, "url": "https://rr1.googlevideo.com/videoplayback?itag=251", "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 130000, "audioChannels": 2}"#,
                hls: "https://manifest.googlevideo.com/api/manifest/hls_variant/playlist/index.m3u8?expire=1766400200",
                loudness: "5"
            ))
        }
        let fallback = try await provider.resolveStream(track)
        XCTAssertEqual(fallback.url.absoluteString, "https://manifest.googlevideo.com/api/manifest/hls_variant/playlist/index.m3u8?expire=1766400200")
        XCTAssertEqual(fallback.loudnessDB, 5)
    }

    func testResolveStreamAbsentZeroAndNonFiniteLoudnessIsNil() async throws {
        let settings = try makeSettings()
        try seedVisitor(settings)
        let provider = try makeStreamProvider(settings: settings, session: makeStubbedSession())
        let track = Track(id: "vid123", title: "Quiet", source: .youtube)
        let format = """
        {"itag": 141, "url": "https://rr1.googlevideo.com/videoplayback?itag=141&expire=1766400000", "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"", "bitrate": 256000, "audioQuality": "AUDIO_QUALITY_HIGH", "audioChannels": 2}
        """

        // playerConfig / audioConfig / loudnessDb absent.
        YTStubURLProtocol.handler = { _ in
            self.stub(body: self.playerResponse(formats: format))
        }
        let absent = try await provider.resolveStream(track)
        XCTAssertNil(absent.loudnessDB)

        // loudnessDb 0 is treated as unknown (Go: `if loudness != 0`).
        YTStubURLProtocol.handler = { _ in
            self.stub(body: self.playerResponse(formats: format, loudness: "0"))
        }
        let zero = try await provider.resolveStream(track)
        XCTAssertNil(zero.loudnessDB)

        // Non-finite values (string NaN) are dropped.
        YTStubURLProtocol.handler = { _ in
            self.stub(body: self.playerResponse(formats: format, loudness: "\"NaN\""))
        }
        let nan = try await provider.resolveStream(track)
        XCTAssertNil(nan.loudnessDB)
    }

    func testParserLoudnessHelperRejectsMissingZeroAndNonFinite() {
        XCTAssertNil(YouTubeParser.loudnessDB(from: [:]))
        XCTAssertNil(YouTubeParser.loudnessDB(from: ["playerConfig": "nope"]))
        XCTAssertNil(YouTubeParser.loudnessDB(from: ["playerConfig": ["audioConfig": [:]]]))
        XCTAssertNil(YouTubeParser.loudnessDB(from: ["playerConfig": ["audioConfig": ["loudnessDb": 0]]]))
        XCTAssertNil(YouTubeParser.loudnessDB(from: ["playerConfig": ["audioConfig": ["loudnessDb": Double.nan]]]))
        XCTAssertNil(YouTubeParser.loudnessDB(from: ["playerConfig": ["audioConfig": ["loudnessDb": Double.infinity]]]))
        XCTAssertNil(YouTubeParser.loudnessDB(from: ["playerConfig": ["audioConfig": ["loudnessDb": -Double.infinity]]]))
        XCTAssertEqual(
            YouTubeParser.loudnessDB(from: ["playerConfig": ["audioConfig": ["loudnessDb": -7.25]]]),
            -7.25
        )
        XCTAssertEqual(
            YouTubeParser.loudnessDB(from: ["playerConfig": ["audioConfig": ["loudnessDb": "-7.25"]]]),
            -7.25
        )
    }
}
