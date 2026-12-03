import Foundation

enum CatalogHTML {
    enum PageElement {
        case script(attributes: Substring, body: Substring)
        case tag(name: String, attributes: Substring, inHead: Bool)
        case text(Substring)
        case title(Substring)

        // An empty declaration still supplies evidence and cannot identify a post.
        var declaredLocation: String? {
            guard case let .tag(name, text, true) = self, name == "link" || name == "meta" else { return nil }
            let fields = CatalogHTML.attributes(in: text)
            if name == "link", fields["rel"]?.lowercased().split(whereSeparator: \.isWhitespace).contains("canonical") == true {
                return fields["href"] ?? ""
            }
            if name == "meta", fields["property"]?.lowercased() == "og:url" {
                return fields["content"] ?? ""
            }
            return nil
        }
    }

    // Only active elements may contribute player assignments or document metadata.
    static func visitPageElements(in html: String, until stop: (PageElement) -> Bool) {
        let tags = #/
            (?is) <!--.*?(?:-->|$) | <!doctype\s+[^>]*>
            | <(noscript|textarea|title|style|xmp|iframe|noembed|noframes)(?=[\s/>])(?:[^>'"]|"[^"]*"|'[^']*')*>(.*?)(?:</\1\s*>|$)
            | <(/?template)(?=[\s/>])(?:[^>'"]|"[^"]*"|'[^']*')*>
            | <script(?=[\s/>])((?:[^>'"]|"[^"]*"|'[^']*')*)>(.*?)(?:</script\s*>|$)
            | <(/?[a-z][a-z0-9:-]*)((?:[^>'"]|"[^"]*"|'[^']*')*)>
            /#
        var remaining = html[...]
        var templateDepth = 0
        var inHead = true   // HTML and metadata fragments can omit the opening head tag.
        while let tag = remaining.firstMatch(of: tags) {
            let text = remaining[..<tag.range.lowerBound]
            if templateDepth == 0, !text.isEmpty, stop(.text(text)) { return }
            if inHead, templateDepth == 0, text.contains(where: { !$0.isWhitespace }) {
                inHead = false
            }
            remaining = remaining[tag.range.upperBound...]
            if let template = tag.3 {
                templateDepth = template.hasPrefix("/") ? max(0, templateDepth - 1) : templateDepth + 1
                continue
            }
            guard templateDepth == 0 else { continue }
            let element: PageElement
            if let attributes = tag.4, let body = tag.5 {
                guard body.endIndex < tag.range.upperBound else { continue }
                element = .script(attributes: attributes, body: body)
            } else if let rawTag = tag.1?.lowercased() {
                if rawTag == "title", inHead, let body = tag.2 { element = .title(body) }
                else {
                    if !["title", "style", "noscript"].contains(rawTag) { inHead = false }
                    continue
                }
            } else if let name = tag.6?.lowercased(), let attributes = tag.7 {
                if !["html", "head", "base", "basefont", "bgsound", "link", "meta"].contains(name) { inHead = false }
                element = .tag(name: name, attributes: attributes, inHead: inHead)
            } else { continue }
            if stop(element) { return }
        }
        if templateDepth == 0, !remaining.isEmpty { _ = stop(.text(remaining)) }
    }

    static func preformattedDocument(in html: String) -> String? {
        var preText: String?
        var closed = false
        visitPageElements(in: html) { element in
            switch element {
            case .tag(name: "pre", attributes: _, inHead: _):
                guard preText == nil else { preText = nil; return true }
                preText = ""
            case .tag(name: "/pre", attributes: _, inHead: _): closed = true
            case .text(let part):
                if preText != nil && !closed { preText?.append(contentsOf: part) }
                else if part.contains(where: { !$0.isWhitespace }) { preText = nil; return true }
            default: break
            }
            return false
        }
        guard closed, let preText else { return nil }
        return decodeHTMLEntities(preText).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeHTMLEntities(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    static func attributes(in text: Substring) -> [String: String] {
        var result: [String: String] = [:]
        for attribute in text.matches(of: #/([^\s/="'<>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/#) {
            let name = attribute.1.lowercased()
            if result[name] == nil {
                result[name] = String(attribute.2 ?? attribute.3 ?? attribute.4 ?? "")
            }
        }
        return result
    }
}
