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

  static func normalizedChannel(_ raw: String) -> String? {
    guard !raw.isEmpty, raw.utf8.allSatisfy({
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
        || $0 == 46 || $0 == 95
    }) else { return nil }
    return raw.lowercased()
  }

  init(_ input: String) throws {
    guard let link = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
      link.scheme?.lowercased() == "https",
      ["www.tiktok.com", "tiktok.com", "m.tiktok.com"].contains(link.host?.lowercased()),
      link.user == nil, link.password == nil, link.rangeOfPort == nil
    else {
      throw PlaylistError("Paste a TikTok creator playlist link.")
    }
    var path = link.percentEncodedPath[...]
    if path.last == "/" { path.removeLast() }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0].isEmpty,
      let creator = parts[1].removingPercentEncoding, creator.first == "@",
      parts[2].removingPercentEncoding == "playlist",
      let slug = parts[3].removingPercentEncoding?.unicodeScalars, let dash = slug.lastIndex(of: "-")
    else {
      throw PlaylistError(
        "Copy the playlist link from the creator’s playlist, including its numeric ID.")
    }
    name = String(slug[..<dash])
    id = String(slug[slug.index(after: dash)...])
    guard digits(id), id.count <= 20, !name.isEmpty,
      let channel = Self.normalizedChannel(String(creator.dropFirst()))
    else {
      throw PlaylistError("Invalid TikTok playlist ID or channel handle.")
    }
    self.channel = channel
    var clean = URLComponents()
    clean.scheme = "https"
    clean.host = "www.tiktok.com"
    let segmentCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
    guard let encodedName = name.addingPercentEncoding(withAllowedCharacters: segmentCharacters) else {
      throw PlaylistError("Invalid playlist name.")
    }
    clean.percentEncodedPath = "/@\(channel)/playlist/\(encodedName)-\(id)"
    guard let canonical = clean.url else { throw PlaylistError("Invalid playlist URL.") }
    url = canonical
  }
}

private func mediaURL(_ raw: Any?) -> URL? {
  guard let raw = raw as? String, let parts = URLComponents(string: raw),
    parts.scheme?.lowercased() == "https", parts.rangeOfPort == nil,
    let url = parts.url, let host = url.host?.lowercased(), url.user == nil, url.password == nil,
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

private struct PlaylistPage {
  let items: [Any]
  let hasMore: Bool?
  let cursor: String?

  func nextCursor() throws -> String? {
    guard let hasMore else { throw PlaylistError("TikTok omitted the playlist pagination flag.") }
    guard hasMore else { return nil }
    guard let cursor, digits(cursor) else { throw PlaylistError("TikTok omitted the next playlist page.") }
    return cursor
  }
}

private func restrictionIsClear(_ value: Any?) -> Bool {
  guard let value else { return true }
  if let number = value as? NSNumber { return number == 0 }
  if let text = value as? String { return text == "0" || text.lowercased() == "false" }
  return false
}

private func stringValue(_ value: Any?) -> String? {
  if let text = value as? String { return text }
  guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
  return number.stringValue
}

// JSONSerialization can round a floating-point token before it reaches the page controls.
private func discretePageControl(_ value: Any?) -> Any? {
  if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
    CFNumberIsFloatType(number) { return nil }
  return value
}

private func hasSuccessfulListingStatus(_ object: Fields) -> Bool {
  let statuses = ["statusCode", "status_code"].compactMap { object[$0] }
  return !statuses.isEmpty && statuses.allSatisfy { stringValue(discretePageControl($0)) == "0" }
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

  private static func seconds(_ token: Substring) -> Double? {
    guard let fields = token.wholeMatch(of: /(?:([0-9]{2,}):)?([0-5][0-9]):([0-5][0-9]\.[0-9]{3})/),
      let hours = Double(fields.1 ?? "0"), let minutes = Double(fields.2),
      let seconds = Double(fields.3)
    else { return nil }
    let value = hours * 3600 + minutes * 60 + seconds
    return value.isFinite ? value : nil
  }

  static func read(_ data: Data, source: String) -> [Self]? {
    guard var text = String(data: data, encoding: .utf8) else { return nil }
    if text.first == "\u{FEFF}" { text.removeFirst() }
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)
    guard let header = lines.first,
      header == "WEBVTT" || header.hasPrefix("WEBVTT ") || header.hasPrefix("WEBVTT\t")
    else { return nil }
    return lines.dropFirst().split(whereSeparator: \.isEmpty).compactMap { block in
      guard let first = block.first,
        first != "NOTE", !first.hasPrefix("NOTE "), !first.hasPrefix("NOTE\t"),
        let index = block.prefix(2).firstIndex(where: { $0.contains("-->") })
      else { return nil }
      let bounds = block[index].split(whereSeparator: { $0 == " " || $0 == "\t" })
      guard bounds.count >= 3, bounds[1] == "-->", let start = seconds(bounds[0]),
        let end = seconds(bounds[2]), end > start
      else { return nil }
      let content = block.suffix(from: block.index(after: index)).joined(separator: "\n")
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

private struct CaptionTrack {
  let bytes: Data
  let language, source: String
  let cues: [SubtitleCue]

  func stage(in directory: URL, movieURL: URL) throws -> PreparedDownload {
    try bytes.write(to: directory.appending(path: "subtitles.vtt"), options: .atomic)
    return PreparedDownload(
      downloadURL: movieURL,
      subtitleTracks: [["file": "subtitles.vtt", "source": source, "language": language]],
      timedSubtitles: cues)
  }
}

struct TikTokPlaylist {
  let link: PlaylistLink
  private let session: URLSession

  init(_ input: String, configuration: URLSessionConfiguration = .ephemeral) throws {
    link = try PlaylistLink(input)
    guard let configuration = configuration.copy() as? URLSessionConfiguration else {
      throw PlaylistError("Could not copy the playlist session configuration.")
    }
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

  private func requireCompleteDocument(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 203 else {
      throw PlaylistError(
        "TikTok returned HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0).")
    }
  }

  private func page(_ cursor: String) async throws -> PlaylistPage {
    var components = URLComponents(string: "https://www.tiktok.com/api/mix/item_list/")!
    components.queryItems = [
      URLQueryItem(name: "mixId", value: link.id), URLQueryItem(name: "count", value: "30"),
      URLQueryItem(name: "cursor", value: cursor), URLQueryItem(name: "aid", value: "1988"),
    ]
    let (data, response) = try await session.data(for: request(components.url!))
    try requireCompleteDocument(response)
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? Fields,
      hasSuccessfulListingStatus(object),
      let items = object["itemList"] as? [Any]
    else {
      throw PlaylistError("TikTok did not return a public playlist listing for @\(link.channel).")
    }
    return PlaylistPage(items: items, hasMore: discretePageControl(object["hasMore"]) as? Bool,
                        cursor: stringValue(discretePageControl(object["cursor"])))
  }

  private func downloadURL(_ item: Fields) -> URL? {
    let author = item["author"] as? Fields
    guard ["privateItem", "isProhibited", "secret"].allSatisfy({ restrictionIsClear(item[$0]) }),
      stringValue(author?["downloadSetting"]) == "0",
      let video = item["video"] as? Fields
    else { return nil }
    return mediaURL(video["downloadAddr"]) ?? mediaURL((video["download"] as? Fields)?["url"])
  }

  private func validatedPostID(_ item: Fields) throws -> String {
    guard let id = stringValue(item["id"]), digits(id),
      item["playlistId"] == nil || stringValue(item["playlistId"]) == link.id,
      let author = (item["author"] as? Fields)?["uniqueId"] as? String,
      PlaylistLink.normalizedChannel(author) == link.channel
    else {
      throw PlaylistError("A playlist entry has an unexpected post ID, creator or playlist.")
    }
    return id
  }

  private func entry(_ item: Fields, id: String, cursor: String) -> PlaylistEntry {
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
      guard let items = page.items as? [Fields] else {
        throw PlaylistError("TikTok returned a malformed playlist entry.")
      }
      cursor = try page.nextCursor()
      for item in items {
        let id = try validatedPostID(item)
        if ids.insert(id).inserted { entries.append(entry(item, id: id, cursor: current)) }
      }
    }
    return Listing(
      id: link.id, name: link.name, channel: link.channel, url: link.url.absoluteString,
      entries: entries)
  }

  func prepare(post: String, cursor: String, directory: URL) async throws -> PreparedDownload {
    guard digits(post), digits(cursor) else { throw PlaylistError("Invalid playlist position.") }
    try Task.checkCancellation()
    let page = try await page(cursor)
    try Task.checkCancellation()
    guard let item = page.items.lazy.compactMap({ $0 as? Fields }).first(where: { stringValue($0["id"]) == post }) else {
      throw PlaylistError("The playlist order changed. Import the playlist again and retry.")
    }
    _ = try validatedPostID(item)
    guard let url = downloadURL(item) else { return PreparedDownload() }
    let tracks = ((item["video"] as? Fields)?["subtitleInfos"] as? [Any]) ?? []
    var emptyTrack: CaptionTrack?
    for case let track as Fields in tracks {
      try Task.checkCancellation()
      guard let language = track["LanguageCodeName"] as? String else { continue }
      let primary = language.prefix(while: { $0 != "-" && $0 != "_" }).lowercased()
      guard primary == "en" || primary == "eng",
        (track["Format"] as? String)?.lowercased() == "webvtt", let address = mediaURL(track["Url"])
      else { continue }
      do {
        let (data, response) = try await session.data(for: request(address))
        try Task.checkCancellation()
        try requireCompleteDocument(response)
        let source = track["Source"] as? String ?? "track"
        guard let cues = SubtitleCue.read(data, source: source) else { continue }
        let candidate = CaptionTrack(bytes: data, language: language, source: source, cues: cues)
        try Task.checkCancellation()
        if !cues.isEmpty { return try candidate.stage(in: directory, movieURL: url) }
        if emptyTrack == nil { emptyTrack = candidate }
      } catch {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
      }
    }
    try Task.checkCancellation()
    if let emptyTrack, let result = try? emptyTrack.stage(in: directory, movieURL: url) { return result }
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
