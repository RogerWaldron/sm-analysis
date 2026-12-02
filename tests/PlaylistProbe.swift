import Foundation

// Exercise metadata and caption requests. The Rust transfer owns movie bytes.
private final class Transport: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    do {
      let url = request.url!
      let data: Data
      switch url.path {
      case "/api/mix/item_list", "/api/mix/item_list/":
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let mix = query.first { $0.name == "mixId" }!.value!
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
        default: preconditionFailure("Unexpected playlist")
        }
        data = try JSONSerialization.data(withJSONObject: [
          "statusCode": 0, "cursor": next ? 40 : 20, "hasMore": !next && mix == "123",
          "itemList": mix != "123" ? [first] : next ? [second, last] : [first, second],
        ])
      case "/cues":
        data = Data("WEBVTT\n\nintro\n00:01.250 --> 00:02.500 align:start\nHello there\n".utf8)
      default: preconditionFailure("Unselected or unrelated URL: " + url.path)
      }
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Length": String(data.count)])!
      client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client!.urlProtocol(self, didLoad: data)
      client!.urlProtocolDidFinishLoading(self)
    } catch { client!.urlProtocol(self, didFailWithError: error) }
  }
}

@main struct Probe {
  static func main() async throws {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [Transport.self]
    let client = try TikTokPlaylist(
      "https://www.tiktok.com/@example/playlist/Sign%20of%20the%20Day-123?lang=en",
      configuration: cfg)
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
