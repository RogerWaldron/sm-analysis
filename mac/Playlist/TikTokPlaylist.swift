import AVFoundation
import Foundation

struct PlaylistError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

private func digits(_ value: String) -> Bool {
  !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
}

struct PlaylistLink {
  let url: URL
  let channel, id, name: String

  init(_ input: String) throws {
    guard let link = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
      link.scheme?.lowercased() == "https",
      ["www.tiktok.com", "tiktok.com", "m.tiktok.com"].contains(link.host?.lowercased()),
      link.user == nil, link.password == nil, link.port == nil
    else {
      throw PlaylistError("Paste a TikTok creator playlist link.")
    }
    let parts = link.path.split(separator: "/").map(String.init)
    guard parts.count == 3, parts[0].hasPrefix("@"), parts[1] == "playlist",
      let dash = parts[2].lastIndex(of: "-")
    else {
      throw PlaylistError(
        "Copy the playlist link from the creator’s playlist, including its numeric ID.")
    }
    channel = String(parts[0].dropFirst()).lowercased()
    name = String(parts[2][..<dash])
    id = String(parts[2][parts[2].index(after: dash)...])
    guard digits(id), id.count <= 20, !name.isEmpty, !channel.isEmpty,
      channel.utf8.allSatisfy({
        (97...122).contains($0) || (48...57).contains($0) || [46, 95].contains($0)
      })
    else {
      throw PlaylistError("Invalid TikTok playlist ID or channel handle.")
    }
    var clean = URLComponents()
    clean.scheme = "https"
    clean.host = "www.tiktok.com"
    clean.path = "/@\(channel)/playlist/\(name)-\(id)"
    guard let canonical = clean.url else { throw PlaylistError("Invalid playlist URL.") }
    url = canonical
  }
}

private func mediaURL(_ raw: Any?) -> URL? {
  guard let raw = raw as? String, let url = URL(string: raw), url.scheme == "https",
    let host = url.host?.lowercased(), url.user == nil, url.password == nil, url.port == nil,
    [
      "tiktok.com", "tiktokcdn.com", "tiktokcdn-us.com", "tiktokcdn-eu.com", "tiktokv.com",
      "tiktokv.us", "tiktokv.eu",
    ].contains(where: { host == $0 || host.hasSuffix("." + $0) })
  else { return nil }
  return url
}

private final class Redirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(mediaURL(request.url?.absoluteString) == nil ? nil : request)
  }
}

private typealias Fields = [String: Any]

private func stringValue(_ value: Any?) -> String? {
  if let text = value as? String { return text }
  guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
  return number.stringValue
}

private func nonnegativeInteger(_ raw: Any?) -> Int64? {
  if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
    let value = Int64(exactly: number), value >= 0 { return value }
  guard let text = raw as? String,
    let value = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)), value >= 0
  else { return nil }
  return value
}

struct PlaylistPost: Encodable {
  let postId: String
  let title: String?
  let publishedAt: Int64?
  let thumbnailUrl: String?
  let hashtags: [String]?
  let likes, comments, shares, views: Int64?
}

struct PlaylistEntry: Encodable {
  let post: PlaylistPost
  let cursor: String
  let saveAvailable: Bool
}

struct Listing: Encodable {
  let id, name, channel, url: String
  let entries: [PlaylistEntry]
}

struct SubtitleCue: Encodable {
  let text: String
  let source: String
  let startSeconds, endSeconds: Double

  static func read(_ data: Data, source: String) -> [Self] {
    let text = String(decoding: data, as: UTF8.self)
      .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    func seconds(_ token: Substring) -> Double? {
      let parts = token.split(separator: ":")
      guard (2...3).contains(parts.count) else { return nil }
      let values = parts.compactMap { Double($0) }
      guard values.count == parts.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
        return nil
      }
      return values.reduce(0) { $0 * 60 + $1 }
    }
    return text.components(separatedBy: "\n\n").compactMap { block in
      let lines = block.components(separatedBy: "\n")
      guard let index = lines.firstIndex(where: { $0.contains(" --> ") }),
        index <= 1, lines.indices.contains(index + 1), !lines[0].hasPrefix("NOTE")
      else { return nil }
      let bounds = lines[index].split(whereSeparator: \.isWhitespace)
      guard bounds.count >= 3, bounds[1] == "-->", let start = seconds(bounds[0]),
        let end = seconds(bounds[2]), end > start
      else { return nil }
      let content = lines[(index + 1)...].joined(separator: "\n").trimmingCharacters(in: .newlines)
      return content.isEmpty
        ? nil : SubtitleCue(text: content, source: source, startSeconds: start, endSeconds: end)
    }
  }
}

struct PreparedDownload: Encodable {
  var downloadURL: URL?
  var subtitleTracks: [[String: String]] = []
  var timedSubtitles: [SubtitleCue] = []
}

struct TikTokPlaylist {
  let link: PlaylistLink
  private let session: URLSession

  init(_ input: String, configuration: URLSessionConfiguration = .ephemeral) throws {
    link = try PlaylistLink(input)
    configuration.urlCache = nil
    configuration.httpShouldSetCookies = false
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 180
    session = URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
  }

  private func request(_ url: URL) -> URLRequest {
    var req = URLRequest(url: url)
    req.setValue(link.url.absoluteString, forHTTPHeaderField: "Referer")
    return req
  }

  private func requireSuccess(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      throw PlaylistError(
        "TikTok returned HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0).")
    }
  }

  private func page(_ cursor: String) async throws -> (items: [Fields], next: String?) {
    var components = URLComponents(string: "https://www.tiktok.com/api/mix/item_list/")!
    components.queryItems = [
      URLQueryItem(name: "mixId", value: link.id), URLQueryItem(name: "count", value: "30"),
      URLQueryItem(name: "cursor", value: cursor), URLQueryItem(name: "aid", value: "1988"),
    ]
    let (data, response) = try await session.data(for: request(components.url!))
    try requireSuccess(response)
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? Fields,
      stringValue(object["statusCode"] ?? object["status_code"]) == "0",
      let items = object["itemList"] as? [Fields], let more = object["hasMore"] as? Bool
    else {
      throw PlaylistError("TikTok did not return a public playlist listing for @\(link.channel).")
    }
    let next = stringValue(object["cursor"])
    if more && !(next.map(digits) ?? false) {
      throw PlaylistError("TikTok omitted the next playlist page.")
    }
    return (items, more ? next : nil)
  }

  private func downloadURL(_ item: Fields) -> URL? {
    let author = item["author"] as? Fields
    let blocked = ["privateItem", "isProhibited", "secret"].contains { item[$0] as? Bool == true }
    guard !blocked, stringValue(author?["downloadSetting"]) == "0",
      let video = item["video"] as? Fields
    else { return nil }
    return mediaURL(video["downloadAddr"]) ?? mediaURL((video["download"] as? Fields)?["url"])
  }

  private func entry(_ item: Fields, cursor: String) throws -> PlaylistEntry {
    guard let id = stringValue(item["id"]), digits(id),
      item["playlistId"] == nil || stringValue(item["playlistId"]) == link.id,
      ((item["author"] as? Fields)?["uniqueId"] as? String)?.lowercased() == link.channel
    else {
      throw PlaylistError("A playlist entry has an unexpected post ID, creator or playlist.")
    }
    let stats = item["stats"] as? Fields
    let statsV2 = item["statsV2"] as? Fields
    func count(_ key: String) -> Int64? {
      return nonnegativeInteger(statsV2?[key]) ?? nonnegativeInteger(stats?[key])
    }
    let video = item["video"] as? Fields
    let title = item["desc"] as? String
    var tags: [String] = []
    var seen = Set<String>()
    var hasTagEvidence = title != nil
    func addTag(_ raw: String) {
      let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" })
      guard !name.isEmpty, !name.contains("#"), !name.contains(where: \.isWhitespace) else { return }
      hasTagEvidence = true
      if seen.insert(name.lowercased()).inserted { tags.append(String(name)) }
    }
    for (key, field) in [("textExtra", "hashtagName"), ("challenges", "title")] {
      guard let entries = item[key] as? [Any] else { continue }
      if entries.isEmpty { hasTagEvidence = true }
      for entry in entries {
        if let name = (entry as? Fields)?[field] as? String { addTag(name) }
      }
    }
    for match in (title ?? "").matches(of: /#([\p{L}\p{M}\p{N}_]+)/) { addTag(String(match.1)) }
    let post = PlaylistPost(
      postId: id, title: title, publishedAt: nonnegativeInteger(item["createTime"]).flatMap { $0 > 0 ? $0 : nil },
      thumbnailUrl: mediaURL(video?["cover"])?.absoluteString,
      hashtags: hasTagEvidence ? tags : nil, likes: count("diggCount"),
      comments: count("commentCount"), shares: count("shareCount"), views: count("playCount"))
    return PlaylistEntry(post: post, cursor: cursor, saveAvailable: downloadURL(item) != nil)
  }

  func list() async throws -> Listing {
    var cursor: String? = "0"
    var pages = Set<String>()
    var ids = Set<String>()
    var entries = [PlaylistEntry]()
    while let current = cursor {
      guard pages.insert(current).inserted else {
        throw PlaylistError("TikTok repeated a playlist page.")
      }
      let page = try await page(current)
      for item in page.items {
        let value = try entry(item, cursor: current)
        if ids.insert(value.post.postId).inserted { entries.append(value) }
      }
      cursor = page.next
    }
    return Listing(
      id: link.id, name: link.name, channel: link.channel, url: link.url.absoluteString,
      entries: entries)
  }

  func prepare(post: String, cursor: String, directory: URL) async throws -> PreparedDownload {
    guard digits(post), digits(cursor) else { throw PlaylistError("Invalid playlist position.") }
    let page = try await page(cursor)
    guard let item = page.items.first(where: { stringValue($0["id"]) == post }) else {
      throw PlaylistError("The playlist order changed. Import the playlist again and retry.")
    }
    _ = try entry(item, cursor: cursor)
    guard let url = downloadURL(item) else { return PreparedDownload() }
    let tracks = ((item["video"] as? Fields)?["subtitleInfos"] as? [Fields]) ?? []
    for track in tracks {
      guard let language = track["LanguageCodeName"] as? String,
        language.lowercased().hasPrefix("en"),
        (track["Format"] as? String)?.lowercased() == "webvtt", let address = mediaURL(track["Url"])
      else { continue }
      do {
        let (data, response) = try await session.data(for: request(address))
        try requireSuccess(response)
        guard
          String(decoding: data.prefix(12), as: UTF8.self).trimmingCharacters(
            in: CharacterSet(charactersIn: "\u{FEFF}")
          ).hasPrefix("WEBVTT")
        else { continue }
        try data.write(to: directory.appending(path: "subtitles.vtt"), options: .atomic)
        let source = track["Source"] as? String ?? "track"
        return PreparedDownload(
          downloadURL: url,
          subtitleTracks: [["file": "subtitles.vtt", "source": source, "language": language]],
          timedSubtitles: SubtitleCue.read(data, source: source))
      } catch { continue }
    }
    return PreparedDownload(downloadURL: url)
  }
}

func verifyMovie(_ movie: URL) async throws {
  let asset = AVURLAsset(url: movie)
  guard try await asset.load(.isPlayable),
    !(try await asset.loadTracks(withMediaType: .video)).isEmpty
  else {
    throw PlaylistError("The download did not contain a playable movie.")
  }
}
