import Foundation

enum ResearchCookies {
    static func belongs(_ domain: String, to platform: Platform) -> Bool {
        let host = domain.lowercased().trimmingPrefix(".")
        let roots = platform == .youtube ? ["youtube.com", "google.com"] : ["tiktok.com"]
        return roots.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func isLoginCookie(_ name: String, for platform: Platform) -> Bool {
        switch platform {
        case .youtube: ["SAPISID", "SID", "__Secure-3PAPISID", "__Secure-3PSID"].contains(name)
        case .tiktok: ["sessionid", "sessionid_ss", "sid_tt"].contains(name)
        }
    }

    static func authenticatedHeader(_ credentials: String?, for url: URL?, now: Date = Date()) -> String? {
        header(credentials, for: url, now: now, requiresLogin: true)
    }

    // Keep each serialized cookie inside its own name/value field.
    private static func validPair(_ name: some StringProtocol, _ value: some StringProtocol) -> Bool {
        !name.isEmpty && name.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) ||
                "!#$%&'*+-.^_`|~".utf8.contains(byte)
        } && !value.utf8.contains(59) && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func usableForResearch(_ credentials: String?, platform: Platform, at now: Date) -> Bool {
        let search = platform == .youtube ? "https://www.youtube.com/results" : "https://www.tiktok.com/search/video"
        return authenticatedHeader(credentials, for: URL(string: search), now: now) != nil
    }

    /// Netscape format retains host-only and path rules and is also understood by yt-dlp.
    static func jar(_ cookies: [HTTPCookie], platform: Platform) -> String? {
        let rows = cookies.compactMap { cookie -> String? in
            guard belongs(cookie.domain, to: platform), validPair(cookie.name, cookie.value) else { return nil }
            let domain = cookie.domain.lowercased()
            let expiry: Int64
            if let date = cookie.expiresDate {
                // Netscape reserves zero for a cookie without an expiry.
                guard let seconds = Int64(exactly: date.timeIntervalSince1970.rounded(.down)), seconds != 0 else { return nil }
                expiry = seconds
            } else {
                expiry = 0
            }
            let fields = [(cookie.isHTTPOnly ? "#HttpOnly_" : "") + domain,
                          domain.hasPrefix(".") ? "TRUE" : "FALSE", cookie.path,
                          cookie.isSecure ? "TRUE" : "FALSE",
                          String(expiry),
                          cookie.name, cookie.value]
            guard fields.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else { return nil }
            return fields.joined(separator: "\t")
        }
        return rows.isEmpty ? nil : (["# Netscape HTTP Cookie File"] + rows.sorted()).joined(separator: "\n") + "\n"
    }

    static func credentials(from fileContents: String, platform: Platform) -> String? {
        if fileContents.hasPrefix("#") || fileContents.contains("\t") { return fileContents }
        let raw = fileContents.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = platform == .youtube ? "www.youtube.com" : "www.tiktok.com"
        var rows = ["# Netscape HTTP Cookie File"]
        for pair in raw.split(separator: ";") {
            let fields = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, validPair(fields[0], fields[1]),
                  pair.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            rows.append("\(host)\tFALSE\t/\tTRUE\t0\t\(fields[0])\t\(fields[1])")
        }
        return rows.count > 1 ? rows.joined(separator: "\n") : nil
    }

    static func header(_ credentials: String?, for url: URL?, now: Date = Date(), requiresLogin: Bool = false) -> String? {
        guard let credentials, let url, url.scheme == "https", let host = url.host?.lowercased(),
              belongs(host, to: .tiktok) || belongs(host, to: .youtube) else { return nil }
        let platform: Platform = belongs(host, to: .youtube) ? .youtube : .tiktok
        let jar: String
        if !credentials.contains("\t") && !credentials.hasPrefix("#") {
            guard ["www.tiktok.com", "www.youtube.com"].contains(host),
                  credentials.rangeOfCharacter(from: .controlCharacters) == nil,
                  let converted = Self.credentials(from: credentials, platform: platform) else { return nil }
            jar = converted
        } else {
            jar = credentials
        }
        let path = url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true)
        let pairs = jar.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }).compactMap { row -> (scope: Int, field: String, login: Bool)? in
            let line = row.trimmingPrefix("#HttpOnly_")
            guard !line.hasPrefix("#") else { return nil }
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 7, validPair(f[5], f[6]), let expires = Int64(f[4]),
                  expires == 0 || Double(expires) > now.timeIntervalSince1970 else { return nil }
            let domain = f[0].lowercased().trimmingPrefix(".")
            guard (host == domain || (f[1] == "TRUE" && host.hasSuffix("." + domain))),
                  belongs(String(domain), to: .tiktok) || belongs(String(domain), to: .youtube) else { return nil }
            let scope = String(f[2])
            guard scope.hasPrefix("/"), path == scope || path.hasPrefix(scope.hasSuffix("/") ? scope : scope + "/") else { return nil }
            return (scope.utf8.count, "\(f[5])=\(f[6])", !f[6].isEmpty && isLoginCookie(String(f[5]), for: platform))
        }
        guard !pairs.isEmpty, !requiresLogin || pairs.contains(where: \.login) else { return nil }
        return pairs.sorted { $0.scope > $1.scope }.map(\.field).joined(separator: "; ")
    }
}
