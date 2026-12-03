import Foundation

extension CommentMiner {
    static func identifiesPost(_ url: URL?, platform: Platform, postID: String) -> Bool {
        guard let url, !postID.isEmpty else { return false }
        if platform == .youtube { return YouTubeLocalScraper.identifiesVideo(url, id: postID) }
        guard let route = URLComponents(url: url, resolvingAgainstBaseURL: false),
              route.scheme?.lowercased() == "https", route.user == nil, route.password == nil,
              route.port == nil || route.port == 443, let host = route.host?.lowercased(),
              ["tiktok.com", "www.tiktok.com", "m.tiktok.com"].contains(host),
              let match = route.percentEncodedPath.wholeMatch(of: /\/@[A-Za-z0-9._-]+\/(?:video|photo)\/([A-Za-z0-9_-]+)\/?/) else { return false }
        return match.1 == postID
    }

    fileprivate static let uiChromePhrases: Set<String> = [
        "log in", "sign up", "following", "for you", "explore", "upload",
        "privacy policy", "terms of service", "community guidelines",
        "tiktok - make your day", "get app", "get coins", "business suite",
        "creator academy", "safety center", "transparency", "accessibility",
        "copyright", "help center", "contact us", "advertise", "developers",
    ]

    fileprivate static func renderedText(_ text: Substring) -> String {
        let named = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " "]
        return String(text).replacing(/&(?:([A-Za-z]+)|#([0-9]+)|#[xX]([A-Fa-f0-9]+));/) { match in
            if let name = match.1 { return named[String(name)] ?? String(match.0) }
            let number = match.2.flatMap { UInt32($0) } ?? match.3.flatMap { UInt32($0, radix: 16) }
            return number.flatMap(Unicode.Scalar.init).map(String.init) ?? String(match.0)
        }
    }

    static func parseComments(from page: FirecrawlLocalScraper.PageResult, platform: Platform, postID: String) -> [ScrapedCommentItem] {
        guard !postID.isEmpty else { return [] }
        var evidence = CommentPage(platform: platform, postID: postID)
        let document = page.html.trimmingCharacters(in: .whitespacesAndNewlines)
        if document.isEmpty {
            evidence.readJSON(page.markdown[...])
        } else if document.hasPrefix("{") || document.hasPrefix("[") {
            evidence.readJSON(document[...])
        } else {
            evidence.readHTML(page.html)
        }
        return evidence.selectedComments()
    }
}

private typealias Fields = [String: Any]

private func cleanQuote(_ raw: String) -> String {
    raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private func nonblank(_ raw: Any?) -> String? {
    guard let text = (raw as? String)?.trimmingUnicodeWhitespace, !text.isEmpty else { return nil }
    return text
}

private func sourceID(_ raw: Any?) -> String? {
    if let string = raw as? String {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    guard let number = integerNumber(raw), number.compare(0) != .orderedAscending else { return nil }
    return number.stringValue
}

private func completeRuns(_ fields: Fields?) -> String? {
    guard let runs = fields?["runs"] as? [Fields], !runs.isEmpty else { return nil }
    let parts = runs.compactMap { $0["text"] as? String }
    return parts.count == runs.count ? nonblank(parts.joined()) : nil
}

private struct CommentPage {
    let platform: Platform
    let postID: String
    private var document = PostIdentityEvidence.missing
    private var structured: [(PostIdentityEvidence, ScrapedCommentItem)] = []
    private var rendered = RenderedComments()

    init(platform: Platform, postID: String) {
        self.platform = platform
        self.postID = postID
    }

    private func tikTokIdentity(_ fields: Fields, isPost: Bool) -> PostIdentityEvidence {
        var result = PostIdentityEvidence.missing
        var keys = ["aweme_id", "awemeId", "itemId", "item_id"]
        if isPost || fields["video"] is Fields { keys.append("id") }
        for key in keys where fields[key] != nil {
            result.include(.identified(by: sourceID(fields[key])))
        }
        return result
    }

    private func identity(_ fields: Fields, isPost: Bool = false) -> PostIdentityEvidence {
        switch platform {
        case .youtube:
            var result = YouTubeLocalScraper.watchEndpointIdentity(fields["currentVideoEndpoint"])
            for case let raw? in [fields["videoId"], (fields["videoDetails"] as? Fields)?["videoId"]] {
                result.include(.identified(by: sourceID(raw)))
            }
            return result
        case .tiktok:
            var result = tikTokIdentity(fields, isPost: isPost)
            let info = fields["itemInfo"] as? Fields
            if let info, !FirecrawlLocalScraper.successfulEnvelope(info) { return .disputed }
            for case let raw? in [fields["itemStruct"], info?["itemStruct"], fields["aweme_detail"]] {
                guard let detail = raw as? Fields, FirecrawlLocalScraper.successfulEnvelope(detail) else { return .disputed }
                let owner = tikTokIdentity(detail, isPost: true)
                result.include(owner == .missing ? .disputed : owner)
            }
            return result
        }
    }

    private func branch(_ fields: Fields, parent: PostIdentityEvidence, isPost: Bool = false) -> PostIdentityEvidence {
        if platform == .tiktok && !FirecrawlLocalScraper.successfulEnvelope(fields) { return .disputed }
        var result = parent
        result.include(identity(fields, isPost: isPost))
        return result
    }

    private func comment(_ item: Fields) -> ScrapedCommentItem? {
        switch platform {
        case .tiktok:
            guard let text = item["text"] as? String else { return nil }
            let user = item["user"] as? Fields
            let author = nonblank(user?["unique_id"]) ?? nonblank(user?["uniqueId"]) ?? nonblank(user?["nickname"])
            return .init(commentID: sourceID(item["cid"]), author: author, text: cleanQuote(text), likes: exactCount(item["digg_count"]))
        case .youtube:
            let content = item["contentText"] as? Fields
            guard let text = completeRuns(content) ?? nonblank(content?["simpleText"]) else { return nil }
            let author = item["authorText"] as? Fields
            return .init(commentID: sourceID(item["commentId"]), author: nonblank(author?["simpleText"]) ?? completeRuns(author),
                         text: cleanQuote(text), likes: exactCount(item["likeCount"]))
        }
    }

    private mutating func walk(_ object: Any, parent: PostIdentityEvidence = .missing, isPost: Bool = false, root: Bool = true) {
        if let list = object as? [Any] {
            for child in list { walk(child, parent: parent, isPost: isPost, root: root) }
            return
        }
        guard let fields = object as? Fields else { return }
        let owner = branch(fields, parent: parent, isPost: isPost)
        if root {
            if platform != .tiktok || FirecrawlLocalScraper.successfulEnvelope(fields) { document.include(owner) }
            if platform == .tiktok, let scope = fields["__DEFAULT_SCOPE__"] as? Fields,
               let detail = scope["webapp.video-detail"] as? Fields {
                document.include(branch(detail, parent: branch(scope, parent: owner)))
            }
        }
        // Preserve sibling order before visiting replies. Related items own only their descendants.
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            if platform == .tiktok, ["comments", "replies", "reply_comment"].contains(key), let items = value as? [Any] {
                for case let item as Fields in items {
                    if let quote = comment(item) { structured.append((branch(item, parent: owner), quote)) }
                }
            } else if platform == .youtube, key == "commentRenderer", let item = value as? Fields, let quote = comment(item) {
                structured.append((branch(item, parent: owner), quote))
            }
            walk(value, parent: owner, isPost: ["itemStruct", "aweme_detail", "itemList"].contains(key), root: false)
        }
    }

    @discardableResult mutating func readJSON(_ text: Substring) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return false }
        walk(object)
        return true
    }

    mutating func readHTML(_ html: String) {
        // Keep the existing precedence of plain JSON over assigned data, regardless of script order.
        var assignments: [Any] = []
        CatalogHTML.visitPageElements(in: html) { element in
            if let raw = element.declaredLocation {
                let base = URL(string: platform == .tiktok ? "https://www.tiktok.com" : "https://www.youtube.com")
                let url = URL(string: CatalogHTML.decodeHTMLEntities(raw), relativeTo: base)?.absoluteURL
                if !CommentMiner.identifiesPost(url, platform: platform, postID: postID) { document = .disputed }
            }
            switch element {
            case .script(let attrs, let body):
                let fields = CatalogHTML.attributes(in: attrs)
                let type = fields["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                guard fields["src"] == nil else { return false }
                if ["", "application/json"].contains(type), readJSON(body) { return false }
                if platform == .youtube {
                    assignments += YouTubeLocalScraper.ScriptAssignments.initialData.objects(in: body, attributes: fields)
                    for case let player as Fields in YouTubeLocalScraper.ScriptAssignments.player.objects(in: body, attributes: fields) {
                        document.include(identity(player))
                    }
                }
            case .tag(let name, let attrs, _) where platform == .tiktok:
                if rendered.visit(name, attributes: attrs) {
                    // Legacy pages can end with a complete JSON payload after the rendered list.
                    let suffix = html[html.index(after: attrs.endIndex)...].drop(while: \.isWhitespace)
                    if suffix.first == "{" || suffix.first == "[", readJSON(suffix) { return true }
                }
            case .text(let body) where platform == .tiktok:
                rendered.append(body)
            default: break
            }
            return false
        }
        for object in assignments { walk(object) }
    }

    func selectedComments() -> [ScrapedCommentItem] {
        let needsMatch = !document.allows(postID, requireMatch: false)
        var selection = CommentSelection()
        if !needsMatch && !rendered.quotes.isEmpty {
            // Even an excluded structured quote must not reappear as an anonymous rendered copy.
            let known = Set(structured.map { $0.1.text })
            for case let text? in rendered.quotes where !known.contains(text) {
                selection.include(.init(author: nil, text: text, likes: nil))
            }
        }
        for (owner, item) in structured where owner.allows(postID, requireMatch: needsMatch) {
            selection.include(item)
        }
        return selection.items
    }
}

private struct CommentSelection {
    private enum Key: Hashable {
        case identified(String)
        case anonymous(String?, String)
    }

    private struct Evidence {
        let id: String?
        let text: String
        var authors = Set<String>()
        var likes = Set<Int>()

        var item: ScrapedCommentItem {
            .init(commentID: id, author: authors.count == 1 ? authors.first : nil,
                  text: text, likes: likes.count == 1 ? likes.first : nil)
        }
    }

    private var indices: [Key: Int] = [:]
    private var ordered: [Evidence] = []
    var items: [ScrapedCommentItem] { ordered.map(\.item) }

    mutating func include(_ item: ScrapedCommentItem) {
        let key = item.commentID.map(Key.identified) ?? .anonymous(item.author, item.text)
        let index: Int
        if let existing = indices[key] {
            // A changed wording may be an edit. Keep the first processable version and its own facts.
            guard ordered[existing].text == item.text else { return }
            index = existing
        } else {
            let text = item.text
            guard ordered.count < 30, text.count <= 320, !text.hasPrefix("http"),
                  !CommentMiner.uiChromePhrases.contains(text.lowercased()), CommentOpportunityAnalyzer.isProcessable(text) else { return }
            index = ordered.count
            indices[key] = index
            ordered.append(Evidence(id: item.commentID, text: text))
        }
        if let author = item.author { ordered[index].authors.insert(author) }
        if let likes = item.likes { ordered[index].likes.insert(likes) }
    }
}

private struct RenderedComments {
    private struct OpenQuote {
        let tag: String
        let index: Int
        var depth = 1
        var text = ""
    }

    private var stack: [OpenQuote] = []
    private(set) var quotes: [String?] = []

    mutating func append(_ body: Substring) {
        guard !stack.isEmpty else { return }
        stack[stack.count - 1].text += CommentMiner.renderedText(body)
    }

    // Return true only when a complete outer quote may be followed by a legacy JSON payload.
    mutating func visit(_ name: String, attributes: Substring) -> Bool {
        if !name.hasPrefix("/"), let role = CatalogHTML.attributes(in: attributes)["data-e2e"],
           ["comment-level-1", "comment-level-2"].contains(role) {
            if !stack.isEmpty { stack[stack.count - 1].text += " " }
            stack.append(OpenQuote(tag: name, index: quotes.count))
            quotes.append(nil)
        } else if !stack.isEmpty {
            let i = stack.count - 1
            if name == "br" { stack[i].text += " " }
            if name == stack[i].tag { stack[i].depth += 1 }
            if name == "/" + stack[i].tag {
                stack[i].depth -= 1
                if stack[i].depth == 0 {
                    let closed = stack.removeLast()
                    quotes[closed.index] = cleanQuote(closed.text)
                    return stack.isEmpty
                }
            }
        }
        return false
    }
}
