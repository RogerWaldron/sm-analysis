import Foundation

private enum CaptionScenario: String, CaseIterable {
  case fallback = "126", onlyEmpty = "127", invalid = "128", cancellation = "129"

  var tracks: [Any] {
    func track(_ path: String, _ language: String = "en") -> [String: String] {
      ["LanguageCodeName": language, "Format": "webvtt", "Source": path,
       "Url": "https://media.tiktok.com/" + path]
    }
    switch self {
    case .fallback:
      return [track("wrong-language", "enm"), "malformed", track("request-failure"),
              track("invalid-signature"), track("empty"), track("partial"), track("timed", "EN-us"), track("unused")]
    case .onlyEmpty: return [track("empty", "eng_US"), track("second-empty")]
    case .invalid: return [track("invalid-signature"), track("invalid-encoding")]
    case .cancellation: return [track("held"), track("after-cancellation")]
    }
  }
}

private let emptyVTT = Data("WEBVTT\n\nNOTE Empty track\n".utf8)

private enum PageScenario: String {
  case failedContinuation = "137", failedCamel = "138", unreadable = "139", missing = "140"
  case snakeOnly = "141", agreeing = "142", partial = "143", pending = "144", transformed = "145"
  case roundedStatus = "146", roundedFlag = "147", roundedCursor = "148", exactCursors = "149"

  func response(cursor: String) throws -> (Int, Data) {
    let row: [String: Any] = ["id": cursor == "0" ? "1" : "2", "author": ["uniqueId": "example"]]
    var page: [String: Any] = ["statusCode": 0, "hasMore": false, "itemList": [row]]
    var status = 200
    switch self {
    case .failedContinuation:
      if cursor == "0" {
        page["hasMore"] = true
        page["cursor"] = "20"
      } else {
        precondition(cursor == "20")
        page["status_code"] = 1
      }
    case .failedCamel:
      page["statusCode"] = 1
      page["status_code"] = 0
    case .unreadable: page["status_code"] = NSNull()
    case .missing: page.removeValue(forKey: "statusCode")
    case .snakeOnly:
      page.removeValue(forKey: "statusCode")
      page["status_code"] = "0"
    case .agreeing: page["status_code"] = "0"
    case .partial: status = 206
    case .pending: status = 202
    case .transformed: status = 203
    case .roundedStatus:
      return (200, Data(#"{"statusCode":1e-400,"hasMore":false,"itemList":[]}"#.utf8))
    case .roundedFlag:
      return (200, Data(#"{"statusCode":0,"hasMore":1e-400,"itemList":[]}"#.utf8))
    case .roundedCursor:
      if cursor == "0" {
        return (200, Data(#"{"statusCode":0,"hasMore":true,"cursor":9007199254740993.0,"itemList":[]}"#.utf8))
      }
    case .exactCursors:
      switch cursor {
      case "0":
        return (200, Data(#"{"statusCode":0,"hasMore":1,"cursor":18446744073709551615,"itemList":[]}"#.utf8))
      case "18446744073709551615":
        page["hasMore"] = 1
        page["cursor"] = "00018446744073709551616"
      case "00018446744073709551616":
        page["hasMore"] = 0
        page["itemList"] = [["id": "3", "author": ["uniqueId": "example"]] as [String: Any]]
      default: preconditionFailure("Unexpected cursor \(cursor)")
      }
    }
    return (status, try JSONSerialization.data(withJSONObject: page))
  }
}

// Keep numeric tokens in their wire spelling until the production JSON decoder sees them.
private func itemNumberPage(_ mix: String) -> Data? {
  let rows: [String]
  switch mix {
  case "150":
    rows = [
      #"{"id":9007199254740993.0,"author":{"uniqueId":"example","downloadSetting":0},"video":{"downloadAddr":"https://media.tiktok.com/wrong"}}"#,
      #"{"id":9007199254740992,"author":{"uniqueId":"example","downloadSetting":0},"video":{"downloadAddr":"https://media.tiktok.com/right"}}"#,
    ]
  case "151":
    rows = [#"{"id":"1","playlistId":151.00000000000001,"author":{"uniqueId":"example"}}"#]
  case "152":
    let restrictions = ["privateItem", "isProhibited", "secret"].enumerated().map { index, key in
      #"{"id":"\#(index + 1)","\#(key)":1e-400,"author":{"uniqueId":"example","downloadSetting":0},"video":{"downloadAddr":"https://media.tiktok.com/movie"}}"#
    }
    rows = restrictions + [
      #"{"id":"4","author":{"uniqueId":"example","downloadSetting":1e-400},"video":{"downloadAddr":"https://media.tiktok.com/movie"}}"#,
      #"{"id":"5","privateItem":false,"author":{"uniqueId":"example","downloadSetting":0},"video":{"downloadAddr":"https://media.tiktok.com/movie"}}"#,
    ]
  case "153":
    rows = [
      #"""
      {"id":18446744073709551615,"playlistId":153,"author":{"uniqueId":"example"},
       "createTime":1.00000000000000001,
       "statsV2":{"diggCount":9007199254740993.0,"commentCount":1e-400,"shareCount":0,"playCount":9223372036854775807},
       "stats":{"diggCount":"17"}}
      """#,
      #"{"id":"00018446744073709551616","author":{"uniqueId":"example"},"createTime":100}"#,
    ]
  default: return nil
  }
  return Data(#"{"statusCode":0,"hasMore":false,"itemList":[\#(rows.joined(separator: ","))]}"#.utf8)
}

private let timedVTT = Data("""
  \u{FEFF}WEBVTT\tEnglish

  00:00.000 --> 1e308:00.000
  discarded

  NOTEBOOK
  00:01.250\t-->\t00:02.500 align:start
  First line
  second line
  """.utf8)

private func availabilityPage(_ mix: String) -> [String: Any]? {
  guard ["132", "133", "134", "135", "136"].contains(mix) else { return nil }
  let primary = "https://media.tiktok.com/movie?token=A%2FB"
  let fallback = "https://media.tiktok.com/alternate?token=C%2BD"
  let invalidPort = "https://media.tiktok.com:99999999999999999999999999/movie"
  func row(_ id: String, flags: [String: Any] = [:], address: String? = nil,
           alternate: String? = nil, forbiddenCaption: Bool = false) -> [String: Any] {
    var item = flags
    item["id"] = id
    item["playlistId"] = mix
    item["author"] = ["uniqueId": "example", "downloadSetting": 0] as [String: Any]
    var video: [String: Any] = ["downloadAddr": address ?? primary]
    if let alternate { video["download"] = ["url": alternate] }
    if forbiddenCaption {
      video["subtitleInfos"] = [["LanguageCodeName": "en", "Format": "webvtt", "Url": "https://media.tiktok.com/unused"]]
    }
    item["video"] = video
    return item
  }
  var page: [String: Any] = ["statusCode": 0, "hasMore": false, "itemList": [row("1")]]
  switch mix {
  case "132":
    page["itemList"] = [
      row("1", flags: ["privateItem": false, "isProhibited": "0", "secret": 0],
          address: "HTTPS://media.tiktok.com/movie?token=A%2FB", alternate: fallback),
      row("2", flags: ["privateItem": "true"], forbiddenCaption: true),
      row("3", flags: ["isProhibited": ["unknown"]], forbiddenCaption: true),
      row("4", flags: ["secret": 2], forbiddenCaption: true),
      row("5", flags: ["secret": "false"], address: invalidPort, alternate: fallback),
      row("6", address: invalidPort, forbiddenCaption: true),
      row("7", flags: ["secret": NSNull()], forbiddenCaption: true),
    ]
  case "133": page["itemList"] = ["malformed", row("1")] as [Any]
  case "134": page["hasMore"] = true
  case "135": page["statusCode"] = 1
  case "136": page["hasMore"] = nil
  default: break
  }
  return page
}

private func hashtagPage() -> [String: Any] {
  let fields: [[String: Any]] = [
    ["desc": " \n\t"], [:], ["desc": "", "challenges": [String]()],
    ["desc": "  Plain caption\n"],
    ["desc": "Try #AD\u{200D}🙂 #हिन्दी and \u{0600}#Tea",
     "textExtra": [["hashtagName": "bad#\u{301}tag"], ["hashtagName": " ##Garden "],
                   ["hashtagName": "\u{200B}tea\u{200B}"]]],
    ["challenges": [["title": "bad#\u{FE0F}\u{20E3}tag"]]], ["desc": ""],
  ]
  let rows = fields.enumerated().map { index, fields in
    fields.merging(["id": String(index + 1), "author": ["uniqueId": "example"]]) { _, added in added }
  }
  return ["statusCode": 0, "hasMore": false, "itemList": rows]
}

// Exercise metadata and caption requests. The Rust transfer owns movie bytes.
private final class Transport: URLProtocol, @unchecked Sendable {
  static let heldRequest = AsyncStream<Void>.makeStream()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    do {
      let url = request.url!
      let data: Data
      var status = 200
      switch url.path {
      case "/api/mix/item_list", "/api/mix/item_list/":
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let mix = query.first { $0.name == "mixId" }!.value!
        if mix == "154" {
          data = try JSONSerialization.data(withJSONObject: hashtagPage())
          break
        }
        if let page = itemNumberPage(mix) {
          data = page
          break
        }
        if let scenario = PageScenario(rawValue: mix) {
          let cursor = query.first { $0.name == "cursor" }!.value!
          let (code, body) = try scenario.response(cursor: cursor)
          status = code
          data = body
          break
        }
        if let page = availabilityPage(mix) {
          data = try JSONSerialization.data(withJSONObject: page)
          break
        }
        let next = query.first { $0.name == "cursor" }?.value == "20"
        func item(_ id: String, setting: Int) -> [String: Any] {
          [
            "id": id, "playlistId": "123",
            "author": ["uniqueId": "example", "downloadSetting": setting],
            "desc": "A greeting #ASL", "statsV2": ["diggCount": "10", "commentCount": "0"],
            "video": [
              "downloadAddr": "https://media.tiktok.com/selected/" + id,
              "playAddr": "https://media.tiktok.com/never-use-playback",
              "subtitleInfos": [
                [
                  "LanguageCodeName": "eng-US", "Format": "webvtt", "Source": "ASR",
                  "Url": "https://media.tiktok.com/cues",
                ]
              ],
            ],
          ]
        }
        var first = item("88", setting: 0)
        first["createTime"] = 0
        first["textExtra"] = [["userId": "123"], ["hashtagName": "Food"], "unusable"] as [Any]
        first["challenges"] = [["title": "Tea"], ["title": "bad tag"], ["title": "food"]]
        first["statsV2"] = ["diggCount": "bad", "commentCount": 0, "shareCount": true, "playCount": -1] as [String: Any]
        first["stats"] = ["diggCount": "10", "commentCount": 4, "playCount": 80]
        var second = item("30", setting: 3)
        second["author"] = ["uniqueId": "example", "downloadSetting": false] as [String: Any]
        second["createTime"] = "100"
        second["desc"] = nil
        second["textExtra"] = [["userId": "123"]]
        var last = item("10", setting: 3)
        last["desc"] = nil
        last["challenges"] = [] as [String]
        switch mix {
        case "123": break
        case "124": first["id"] = true; first["playlistId"] = mix
        case "125": first["playlistId"] = ["invalid"]
        case "130", "131":
          first["playlistId"] = mix
          first["author"] = ["uniqueId": mix == "130" ? "K" : "STUDY_K.2", "downloadSetting": 0] as [String: Any]
          if mix == "131" {
            precondition(request.value(forHTTPHeaderField: "Referer") == "https://www.tiktok.com/@study_k.2/playlist/A%2FB-131")
          }
        default:
          guard let scenario = CaptionScenario(rawValue: mix),
            var video = first["video"] as? [String: Any] else { preconditionFailure("Unexpected playlist") }
          first["playlistId"] = mix
          video["subtitleInfos"] = scenario.tracks
          first["video"] = video
        }
        data = try JSONSerialization.data(withJSONObject: [
          "statusCode": 0, "cursor": next ? 40 : 20, "hasMore": !next && mix == "123",
          "itemList": mix != "123" ? [first] : next ? [second, last] : [first, second],
        ])
      case "/cues":
        data = Data("WEBVTT\n\nintro\n00:01.250 --> 00:02.500 align:start\nHello there\n".utf8)
      case "/empty": data = emptyVTT
      case "/second-empty": data = Data("WEBVTT\n\n".utf8)
      case "/partial":
        status = 206
        data = Data("WEBVTT\n\n00:00.000 --> 00:01.000\nOnly the first cue\n".utf8)
      case "/timed": data = timedVTT
      case "/invalid-signature":
        data = Data("WEBVTTjunk\n\n00:10.000 --> 00:11.000\nWrong document".utf8)
      case "/invalid-encoding": data = Data("WEBVTT\n\n".utf8) + Data([0xff])
      case "/request-failure": throw URLError(.networkConnectionLost)
      case "/held":
        Self.heldRequest.continuation.yield(())
        return
      default: preconditionFailure("Unselected or unrelated URL: " + url.path)
      }
      var headers = ["Content-Length": String(data.count)]
      if status == 206 { headers["Content-Range"] = "bytes 0-\(data.count - 1)/\(data.count + 60)" }
      let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
      client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client!.urlProtocol(self, didLoad: data)
      client!.urlProtocolDidFinishLoading(self)
    } catch { client!.urlProtocol(self, didFailWithError: error) }
  }
}

private func checkPlaylistLinks(configuration: URLSessionConfiguration) async throws {
  let cases = [("A%2FB", "A/B"), ("A%252FB", "A%2FB"), ("%3F%23%25", "?#%"),
               ("Caf%C3%A9%20-%20tea", "Café - tea"), ("Tea%D8%80", "Tea\u{0600}")]
  for host in ["tiktok.com", "m.tiktok.com", "www.tiktok.com"] {
    for (encoded, name) in cases {
      let link = try PlaylistLink(" https://" + host + "/%40STUDY_K.2/playlist/" + encoded + "-123/?lang=en#share ")
      precondition(link.channel == "study_k.2" && link.id == "123" && link.name == name)
      precondition(link.url.absoluteString == "https://www.tiktok.com/@study_k.2/playlist/" + encoded + "-123")
      let reparsed = try PlaylistLink(link.url.absoluteString)
      precondition(reparsed.name == name && reparsed.url == link.url)
    }
  }
  for address in [
    "tiktok.com/@a%2Fplaylist/Demo-123", "tiktok.com/@a/playlist%2FDemo-123",
    "tiktok.com/@a//playlist/Demo-123", "tiktok.com/@a/playlist//Demo-123",
    "tiktok.com/@a/playlist/A/B-123", "tiktok.com/@a/playlist/%FF-123",
    "tiktok.com/@a/playlist/-123", "tiktok.com/@a/playlist/Demo-",
    "tiktok.com/@a/playlist/Demo-١٢٣", "tiktok.com/@a/playlist/Demo-123456789012345678901",
    "tiktok.com/@K/playlist/Demo-123", "tiktok.com:443/@a/playlist/Demo-123",
    "tiktok.com:99999999999999999999999999/@a/playlist/Demo-123",
  ] {
    precondition((try? PlaylistLink("https://" + address)) == nil, address)
  }
  let longestID = "00000000000000000001"
  let longest = try PlaylistLink("https://tiktok.com/@a/playlist/Demo-" + longestID)
  precondition(longest.id == longestID)
  let invalid = try TikTokPlaylist("https://www.tiktok.com/@k/playlist/Demo-130", configuration: configuration)
  do {
    _ = try await invalid.list()
    preconditionFailure("Provider author outside the handle alphabet was accepted")
  } catch let error as PlaylistError { precondition(error.message.contains("unexpected post ID")) }

  let client = try TikTokPlaylist("https://m.tiktok.com/@STUDY_K.2/playlist/A%2fB-131?lang=en", configuration: configuration)
  let listing = try await client.list()
  precondition(listing.channel == "study_k.2" && listing.name == "A/B" && listing.id == "131")
  precondition(listing.entries.map(\.post.postId) == ["88"])
  let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(listing)) as? [String: Any]
  guard let url = json?["url"] as? String else { preconditionFailure("Missing listing URL") }
  let stored = try PlaylistLink(url)
  precondition(stored.url == client.link.url && stored.name == listing.name && stored.id == listing.id)
}

private func checkSaveAvailability(configuration: URLSessionConfiguration, directory: URL) async throws {
  func client(_ mix: String, creator: String = "example") throws -> TikTokPlaylist {
    try TikTokPlaylist("https://www.tiktok.com/@" + creator + "/playlist/Example-" + mix, configuration: configuration)
  }
  let offers = try client("132")
  let listing = try await offers.list()
  let expected: [String?] = ["HTTPS://media.tiktok.com/movie?token=A%2FB", nil, nil, nil,
                             "https://media.tiktok.com/alternate?token=C%2BD", nil, nil]
  precondition(listing.entries.map(\.saveAvailable) == expected.map { $0 != nil })
  for (entry, url) in zip(listing.entries, expected) {
    let prepared = try await offers.prepare(post: entry.post.postId, cursor: entry.cursor, directory: directory)
    precondition(prepared.downloadURL?.absoluteString == url && prepared.subtitleTracks.isEmpty)
  }
  for (mix, errorText) in [("133", "malformed playlist entry"), ("134", "next playlist page"),
                           ("136", "pagination flag")] {
    let partial = try client(mix)
    do {
      _ = try await partial.list()
      preconditionFailure("Incomplete listing accepted")
    } catch let error as PlaylistError { precondition(error.message.contains(errorText)) }
    let prepared = try await partial.prepare(post: "1", cursor: "0", directory: directory)
    precondition(prepared.downloadURL?.absoluteString == "https://media.tiktok.com/movie?token=A%2FB")
  }
  do {
    _ = try await client("135").list()
    preconditionFailure("Failed provider status accepted")
  } catch let error as PlaylistError { precondition(error.message.contains("public playlist listing")) }
  for (mix, creator, post, errorText) in [("125", "example", "88", "unexpected post ID"),
      ("130", "k", "88", "unexpected post ID"), ("135", "example", "1", "public playlist listing"),
      ("133", "example", "99", "playlist order changed")] {
    do {
      _ = try await client(mix, creator: creator).prepare(post: post, cursor: "0", directory: directory)
      preconditionFailure("Invalid selection prepared")
    } catch let error as PlaylistError { precondition(error.message.contains(errorText)) }
  }
}

private func checkPlaylistHashtags(configuration: URLSessionConfiguration) async throws {
  let playlist = try TikTokPlaylist("https://www.tiktok.com/@example/playlist/Study-154", configuration: configuration)
  let posts = try await playlist.list().entries.map(\.post)
  precondition(posts.map(\.postId) == ["1", "2", "3", "4", "5", "6", "7"])
  for index in [0, 1, 5, 6] { precondition(posts[index].title == nil && posts[index].hashtags == nil) }
  precondition(posts[2].title == nil && posts[2].hashtags == [])
  precondition(posts[3].title == "  Plain caption\n" && posts[3].hashtags == [])
  precondition(posts[4].hashtags == ["Garden", "\u{200B}tea\u{200B}", "AD", "हिन्दी", "Tea"])
}

private func checkItemNumbers(configuration: URLSessionConfiguration, directory: URL) async throws {
  func client(_ mix: String) throws -> TikTokPlaylist {
    try TikTokPlaylist("https://www.tiktok.com/@example/playlist/Example-" + mix, configuration: configuration)
  }
  for mix in ["150", "151"] {
    do {
      _ = try await client(mix).list()
      preconditionFailure("Listing accepted a rounded identity")
    } catch let error as PlaylistError { precondition(error.message.contains("unexpected post ID")) }
  }
  let selected = try await client("150").prepare(post: "9007199254740992", cursor: "0", directory: directory)
  precondition(selected.downloadURL?.absoluteString == "https://media.tiktok.com/right")
  do {
    _ = try await client("151").prepare(post: "1", cursor: "0", directory: directory)
    preconditionFailure("Selection accepted a rounded playlist ID")
  } catch let error as PlaylistError { precondition(error.message.contains("unexpected post ID")) }

  let offers = try client("152")
  let listing = try await offers.list()
  precondition(listing.entries.map(\.saveAvailable) == [false, false, false, false, true])
  for entry in listing.entries {
    let prepared = try await offers.prepare(post: entry.post.postId, cursor: entry.cursor, directory: directory)
    precondition((prepared.downloadURL != nil) == entry.saveAvailable)
  }

  let metrics = try await client("153").list()
  precondition(metrics.entries.map(\.post.postId) == ["18446744073709551615", "00018446744073709551616"])
  let first = metrics.entries[0].post
  precondition(first.likes == 17 && first.comments == nil && first.shares == 0 && first.views == Int64.max)
  precondition(first.publishedAt == nil && metrics.entries[1].post.publishedAt == 100)
}

private func checkPageResponses(configuration: URLSessionConfiguration, directory: URL) async throws {
  func client(_ scenario: PageScenario) throws -> TikTokPlaylist {
    try TikTokPlaylist("https://www.tiktok.com/@example/playlist/Example-" + scenario.rawValue, configuration: configuration)
  }
  for scenario in [PageScenario.snakeOnly, .agreeing, .transformed] {
    let listing = try await client(scenario).list()
    precondition(listing.entries.map(\.post.postId) == ["1"])
  }
  let exact = try await client(.exactCursors).list()
  precondition(exact.entries.map(\.cursor) == ["18446744073709551615", "00018446744073709551616"])
  for (scenario, reason) in [(PageScenario.roundedFlag, "pagination flag"), (.roundedCursor, "next playlist page")] {
    do {
      _ = try await client(scenario).list()
      preconditionFailure("Listing accepted \(scenario)")
    } catch let error as PlaylistError { precondition(error.message.contains(reason)) }
  }
  let failed: [(PageScenario, String)] = [
    (.failedContinuation, "public playlist listing"), (.failedCamel, "public playlist listing"),
    (.unreadable, "public playlist listing"), (.missing, "public playlist listing"),
    (.partial, "HTTP 206"), (.pending, "HTTP 202"), (.roundedStatus, "public playlist listing"),
  ]
  for (scenario, reason) in failed {
    let playlist = try client(scenario)
    do {
      _ = try await playlist.list()
      preconditionFailure("Listing accepted \(scenario)")
    } catch let error as PlaylistError { precondition(error.message.contains(reason)) }
    let continuation = scenario == .failedContinuation
    do {
      _ = try await playlist.prepare(post: continuation ? "2" : "1", cursor: continuation ? "20" : "0", directory: directory)
      preconditionFailure("Preparation accepted \(scenario)")
    } catch let error as PlaylistError { precondition(error.message.contains(reason)) }
  }
}

private func checkCueParsing() throws {
  let invalid = [
    "01::02.000", "00:60.000", "60:00.000", "00:60:00.000", "-01:00.000",
    "01:1.000", "00:01.12", "00:01.1234", "1e308:00.000",
    String(repeating: "9", count: 308) + ":00:00.000",
  ]
  for separator in ["\n", "\r\n", "\r"] {
    var lines = ["WEBVTT", "", "", "NOTE\tA comment", "ignored", "", "",
                 "NOTEBOOK", "00:59.999\t--> 01:00.000 align:start", "first", "line", ""]
    for end in invalid + ["00:00.000"] {
      lines += ["00:00.000 --> " + end, "bad interval", ""]
    }
    lines += ["", "010:01:02.000 --> 010:01:03.500", "last"]
    let data = Data(lines.joined(separator: separator).utf8)
    guard let cues = SubtitleCue.read(data, source: "test") else { preconditionFailure("Missing document") }
    precondition(cues.map(\.text) == ["first\nline", "last"])
    precondition(cues.map(\.startSeconds) == [59.999, 36_062])
    precondition(cues.map(\.endSeconds) == [60, 36_063.5])
    _ = try JSONEncoder().encode(cues)
  }
}

private func checkCaptionPreparation(configuration: URLSessionConfiguration, root: URL) async throws {
  for scenario in CaptionScenario.allCases {
    let directory = root.appending(path: scenario.rawValue)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "subtitles.vtt")
    let link = "https://www.tiktok.com/@example/playlist/Example-" + scenario.rawValue
    let client = try TikTokPlaylist(link, configuration: configuration)
    let expectedBytes: Data?
    let expectedTracks: [[String: String]]
    let expectedText: [String]
    switch scenario {
    case .fallback:
      expectedBytes = timedVTT
      expectedTracks = [["file": "subtitles.vtt", "source": "timed", "language": "EN-us"]]
      expectedText = ["First line\nsecond line"]
    case .onlyEmpty:
      expectedBytes = emptyVTT
      expectedTracks = [["file": "subtitles.vtt", "source": "empty", "language": "eng_US"]]
      expectedText = []
    case .invalid:
      expectedBytes = nil
      expectedTracks = []
      expectedText = []
    case .cancellation:
      let work = Task {
        defer { Transport.heldRequest.continuation.finish() }
        return try await client.prepare(post: "88", cursor: "0", directory: directory)
      }
      let started: Void? = await Transport.heldRequest.stream.first { _ in true }
      precondition(started != nil, "The task ended before the subtitle request")
      work.cancel()
      do {
        _ = try await work.value
        preconditionFailure("A cancelled download returned success")
      } catch {
        precondition(error is CancellationError || (error as? URLError)?.code == .cancelled)
      }
      precondition(!FileManager.default.fileExists(atPath: file.path))
      continue
    }
    let saved = try await client.prepare(post: "88", cursor: "0", directory: directory)
    precondition(saved.downloadURL?.absoluteString == "https://media.tiktok.com/selected/88")
    _ = try JSONEncoder().encode(saved)
    precondition(saved.subtitleTracks == expectedTracks && saved.timedSubtitles.map(\.text) == expectedText)
    precondition(saved.timedSubtitles.allSatisfy { $0.source == expectedTracks.first?["source"] })
    if let expectedBytes {
      let bytes = try Data(contentsOf: file)
      precondition(bytes == expectedBytes)
    } else {
      precondition(!FileManager.default.fileExists(atPath: file.path))
    }
  }
}

@main struct Probe {
  static func main() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [Transport.self]
    let cache = URLCache(memoryCapacity: 1024, diskCapacity: 0)
    cfg.urlCache = cache
    cfg.httpShouldSetCookies = true
    cfg.timeoutIntervalForRequest = 71
    cfg.timeoutIntervalForResource = 211
    try await checkPlaylistLinks(configuration: cfg)
    let client = try TikTokPlaylist(
      "https://www.tiktok.com/@example/playlist/Sign%20of%20the%20Day-123?lang=en",
      configuration: cfg)
    precondition(cfg.urlCache === cache && cfg.httpShouldSetCookies)
    precondition(cfg.timeoutIntervalForRequest == 71 && cfg.timeoutIntervalForResource == 211)
    precondition((try? PlaylistLink("https://www.tiktok.com/@example")) == nil)
    precondition(
      (try? PlaylistLink("https://www.tiktok.com.fake/@example/playlist/example-1")) == nil)
    let listing = try await client.list()
    precondition(listing.entries.map(\.post.postId) == ["88", "30", "10"])
    let first = listing.entries[0].post
    precondition(
      first.likes == 10 && first.comments == 0 && first.shares == nil && first.views == 80
        && first.hashtags == ["Food", "Tea", "ASL"])
    precondition(first.publishedAt == nil && listing.entries[1].post.publishedAt == 100)
    precondition(listing.entries[1].post.hashtags == nil && listing.entries[2].post.hashtags == [])
    for invalidID in ["124", "125"] {
      let invalid = try TikTokPlaylist("https://www.tiktok.com/@example/playlist/Example-" + invalidID, configuration: cfg)
      do {
        _ = try await invalid.list()
        preconditionFailure("An invalid post or playlist identifier was accepted")
      } catch let error as PlaylistError { precondition(error.message.contains("unexpected post ID")) }
    }
    precondition(listing.entries.map(\.saveAvailable) == [true, false, false])
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await checkSaveAvailability(configuration: cfg, directory: dir)
    try await checkPageResponses(configuration: cfg, directory: dir)
    try await checkItemNumbers(configuration: cfg, directory: dir)
    try await checkPlaylistHashtags(configuration: cfg)
    try checkCueParsing()
    try await checkCaptionPreparation(configuration: cfg, root: dir)
    let blocked = try await client.prepare(post: "30", cursor: "0", directory: dir)
    precondition(blocked.downloadURL == nil && blocked.timedSubtitles.isEmpty)
    let saved = try await client.prepare(post: "88", cursor: "0", directory: dir)
    precondition(
      saved.downloadURL?.absoluteString == "https://media.tiktok.com/selected/88"
        && saved.timedSubtitles.count == 1
        && saved.timedSubtitles[0].startSeconds == 1.25)
    precondition(
      saved.timedSubtitles[0].endSeconds == 2.5 && saved.timedSubtitles[0].text == "Hello there")
    try await verifyMovie(URL(fileURLWithPath: "fixtures/role-study.mp4"))
    do {
      try await verifyMovie(dir.appending(path: "subtitles.vtt"))
      preconditionFailure("a subtitle file passed movie verification")
    } catch {}
    print("Verified playlist order, offered download URL, timed subtitles and movie validation.")
  }
}
