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
        guard let host = url?.host, let header = header(credentials, for: url, now: now) else { return nil }
        let platform: Platform = belongs(host, to: .youtube) ? .youtube : .tiktok
        let hasLogin = header.split(separator: ";").contains { pair in
            let fields = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return fields.count == 2 && !fields[1].isEmpty
                && isLoginCookie(fields[0].trimmingCharacters(in: .whitespaces), for: platform)
        }
        return hasLogin ? header : nil
    }

    static func usableForResearch(_ credentials: String?, platform: Platform, at now: Date) -> Bool {
        let search = platform == .youtube ? "https://www.youtube.com/results" : "https://www.tiktok.com/search/video"
        return authenticatedHeader(credentials, for: URL(string: search), now: now) != nil
    }

    /// Netscape format retains host-only and path rules and is also understood by yt-dlp.
    static func jar(_ cookies: [HTTPCookie], platform: Platform) -> String? {
        let rows = cookies.compactMap { cookie -> String? in
            guard belongs(cookie.domain, to: platform) else { return nil }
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
            guard fields.count == 2, !fields[0].isEmpty,
                  pair.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            rows.append("\(host)\tFALSE\t/\tTRUE\t0\t\(fields[0])\t\(fields[1])")
        }
        return rows.count > 1 ? rows.joined(separator: "\n") : nil
    }

    static func header(_ credentials: String?, for url: URL?, now: Date = Date()) -> String? {
        guard let credentials, let url, url.scheme == "https", let host = url.host?.lowercased(),
              belongs(host, to: .tiktok) || belongs(host, to: .youtube) else { return nil }
        if !credentials.contains("\t") && !credentials.hasPrefix("#") {
            // Explicitly supplied legacy headers apply only to the platform's canonical HTTPS host.
            guard ["www.tiktok.com", "www.youtube.com"].contains(host),
                  !credentials.isEmpty, credentials.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return credentials
        }
        let path = url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true)
        let pairs = credentials.split(whereSeparator: \.isNewline).compactMap { row -> (Int, String)? in
            let line = row.trimmingPrefix("#HttpOnly_")
            guard !line.hasPrefix("#") else { return nil }
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 7, !f[5].isEmpty, let expires = Int64(f[4]),
                  expires == 0 || Double(expires) > now.timeIntervalSince1970 else { return nil }
            let domain = f[0].lowercased().trimmingPrefix(".")
            guard (host == domain || (f[1] == "TRUE" && host.hasSuffix("." + domain))),
                  belongs(String(domain), to: .tiktok) || belongs(String(domain), to: .youtube) else { return nil }
            let scope = String(f[2])
            guard scope.hasPrefix("/"), path == scope || path.hasPrefix(scope.hasSuffix("/") ? scope : scope + "/") else { return nil }
            return (scope.count, "\(f[5])=\(f[6])")
        }.sorted { $0.0 > $1.0 }.map(\.1)
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }
}
