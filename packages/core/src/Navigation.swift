import Foundation

public enum Navigation {
    public static let blank = "bark://newtab"
    public static func isWebURL(_ value: String) -> Bool {
        guard value.count <= 16_384, !value.contains(where: { $0.isWhitespace || $0.asciiValue.map { $0 < 32 } == true }),
              let url = URLComponents(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return true
    }

    public static func resolve(_ input: String, engine: SearchEngine = .duckduckgo) -> String {
        let value = String(input.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16_384))
        if value.isEmpty || value == blank { return blank }
        if isWebURL(value) { return value }
        let local = value.range(of: #"^(localhost|127(?:\.\d{1,3}){3}|\[::1\])(?::\d+)?(?:[/?#]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
        let host = value.range(of: #"^(?:[\p{L}\d-]+\.)+[\p{L}\d-]+(?::\d+)?(?:[/?#]|$)"#, options: .regularExpression) != nil
        if !value.contains(where: { $0.isWhitespace }), local || host {
            let candidate = (local ? "http://" : "https://") + value
            if isWebURL(candidate) { return candidate }
        }
        var url = URLComponents(string: engine.searchURL)!
        url.queryItems = [URLQueryItem(name: "q", value: value)]
        return url.string!
    }

    public static func display(_ value: String) -> String {
        if value == blank { return "New tab" }
        guard let url = URLComponents(string: value) else { return value }
        return (url.host ?? value) + (url.path == "/" ? "" : url.path)
    }

    /// The link to hand out when copying a page: tracking parameters (utm_*, click IDs,
    /// Amazon's ref/qid/crid noise, share IDs) are dropped, everything else is kept as-is.
    public static func shareableURL(_ value: String) -> String {
        guard isWebURL(value), var url = URLComponents(string: value), let host = url.host?.lowercased() else { return value }
        let site = Tracking.site(for: host)
        if site == .amazon, let ref = url.percentEncodedPath.range(of: #"/ref=[^/]*/?$"#, options: .regularExpression) {
            // /dp/B0XXXX/ref=sr_1_3 → /dp/B0XXXX
            url.percentEncodedPath.removeSubrange(ref)
        }
        if let items = url.percentEncodedQueryItems {
            let kept = items.filter { !Tracking.isTracker($0.name, site: site) }
            if kept.count != items.count { url.percentEncodedQueryItems = kept.isEmpty ? nil : kept }
        }
        return url.string ?? value
    }
}

private enum Tracking {
    enum Site { case amazon, youtube, spotify, instagram, twitter, other }

    static func site(for host: String) -> Site {
        func matches(_ domains: [String]) -> Bool { domains.contains { host == $0 || host.hasSuffix("." + $0) } }
        let labels = host.split(separator: ".")
        if labels.contains("amazon") || matches(["amzn.to", "amzn.com", "a.co"]) { return .amazon }
        if matches(["youtube.com", "youtu.be"]) { return .youtube }
        if matches(["spotify.com", "spotify.link"]) { return .spotify }
        if matches(["instagram.com", "threads.net"]) { return .instagram }
        if matches(["twitter.com", "x.com"]) { return .twitter }
        return .other
    }

    static let everywhere: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid",
        "li_fat_id", "igshid", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking",
        "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "rb_clickid", "s_cid", "srsltid",
        "_ga", "_gl", "wickedid", "epik", "irclickid", "cvid", "ocid",
    ]
    static let amazon: Set<String> = [
        "ref", "ref_", "crid", "qid", "sprefix", "sr", "dib", "dib_tag", "content-id", "_encoding", "pd_rd_w",
        "pd_rd_wg", "pd_rd_r", "pd_rd_i", "pd_rd_plhdr", "linkcode", "linkid", "tag", "camp", "creative",
        "creativeasin", "ascsubtag", "social_share", "starsleft", "skiptwisterog", "spia", "sbo", "keywords",
        "hvadid", "hvpos", "hvnetw", "hvrand", "hvpone", "hvptwo", "hvqmt", "hvdev", "hvdvcmdl", "hvlocint",
        "hvlocphy", "hvtargid", "hydadcr", "adgrpid", "rnid", "sp_csd", "spla", "nodeid",
    ]

    static func isTracker(_ rawName: String, site: Site) -> Bool {
        let name = rawName.lowercased()
        if name.hasPrefix("utm_") || everywhere.contains(name) { return true }
        switch site {
        case .amazon: return amazon.contains(name) || name.hasPrefix("pf_rd_") || name.hasPrefix("pd_rd_")
        case .youtube: return ["si", "pp", "feature"].contains(name)
        case .spotify: return ["si", "context", "nd", "_branch_match_id", "_branch_referrer"].contains(name)
        case .instagram: return ["igsh", "img_index"].contains(name)
        case .twitter: return ["s", "t", "ref_src", "ref_url"].contains(name)
        case .other: return false
        }
    }
}

public enum SearchEngine: String, Codable, CaseIterable, Sendable {
    case duckduckgo, google, bing
    public var searchURL: String {
        switch self {
        case .duckduckgo: return "https://duckduckgo.com/"
        case .google: return "https://www.google.com/search"
        case .bing: return "https://www.bing.com/search"
        }
    }
}
