import Foundation

// MARK: - Parsed feed

public struct ParsedEpisode: Equatable {
    public var guid = ""
    public var title = ""
    public var summary = ""
    public var pubDate: Date?
    public var duration: Double = 0
    public var enclosureURL = ""
    public var enclosureType = ""
    public var enclosureLength: Int64 = 0
    public var imageURL = ""
    public init() {}
}

public struct ParsedFeed: Equatable {
    public var title = ""
    public var author = ""
    public var summary = ""
    public var link = ""
    public var imageURL = ""
    public var language = ""
    public var categories: [String] = []
    public var items: [ParsedEpisode] = []
    public init() {}
}

public enum PodcastFeedError: Error, LocalizedError, Equatable {
    case notAFeed
    case badURL
    case http(Int)
    public var errorDescription: String? {
        switch self {
        case .notAFeed: return "That address isn't a podcast feed."
        case .badURL: return "That isn't a valid feed address."
        case .http(let c): return "The server answered with an error (\(c))."
        }
    }
}

// MARK: - Text helpers

public enum PodcastText {
    /// `itunes:duration` in seconds: "3600", "62:03", "1:02:03", "34.5". Anything else is 0.
    public static func parseDuration(_ s: String) -> Double {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return 0 }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 3 else { return 0 }
        var total = 0.0
        for p in parts {
            guard let v = Double(p.trimmingCharacters(in: .whitespaces)), v >= 0, v.isFinite else { return 0 }
            total = total * 60 + v
        }
        return total
    }

    /// HTML (or plain) show notes as readable plain text.
    public static func plain(_ html: String) -> String {
        var s = html
        for (pat, rep) in [("(?i)<br\\s*/?>", "\n"), ("(?i)</p>", "\n"), ("(?i)</li>", "\n"), ("<[^>]+>", "")] {
            s = s.replacingOccurrences(of: pat, with: rep, options: .regularExpression)
        }
        for (e, r) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: e, with: r)
        }
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s*\\n\\s*", with: "\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum PodcastDates {
    private static let zones: [String: String] = [
        "GMT": "+0000", "UT": "+0000", "UTC": "+0000", "Z": "+0000",
        "EST": "-0500", "EDT": "-0400", "CST": "-0600", "CDT": "-0500",
        "MST": "-0700", "MDT": "-0600", "PST": "-0800", "PDT": "-0700",
    ]
    private static let formats4 = [
        "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z",
        "dd MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
        "EEE, dd MMM yyyy HH:mm:ss", "dd MMM yyyy HH:mm:ss",
    ]
    private static let formats2 = [
        "EEE, dd MMM yy HH:mm:ss Z", "EEE, d MMM yy HH:mm:ss Z", "dd MMM yy HH:mm:ss Z", "EEE, dd MMM yy HH:mm:ss",
    ]

    /// RFC 822 (RSS pubDate) with the usual real-world variations; falls back to ISO 8601.
    public static func parse(_ raw: String) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if let space = s.lastIndex(of: " ") {
            let tail = String(s[s.index(after: space)...])
            if let off = zones[tail.uppercased()] { s = String(s[..<space]) + " " + off }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.isLenient = true
        let twoDigitYear = s.range(of: "^(\\w{3}, )?\\d{1,2} \\w{3} \\d{2} ", options: .regularExpression) != nil
        for fmt in (twoDigitYear ? formats2 : formats4) {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: s)
    }
}

// MARK: - RSS parser

public enum PodcastFeedParser {
    public static func parse(_ data: Data) throws -> ParsedFeed {
        let d = FeedXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = d
        parser.shouldProcessNamespaces = false
        let ok = parser.parse()
        guard d.sawRSS, ok || !d.feed.items.isEmpty || !d.feed.title.isEmpty else { throw PodcastFeedError.notAFeed }
        var feed = d.feed
        if feed.imageURL.isEmpty { feed.imageURL = d.fallbackImage }
        feed.summary = PodcastText.plain(feed.summary)
        feed.items = feed.items.map { var i = $0; i.summary = PodcastText.plain(i.summary); return i }
        return feed
    }
}

private final class FeedXMLDelegate: NSObject, XMLParserDelegate {
    var feed = ParsedFeed()
    var fallbackImage = ""
    var sawRSS = false
    private var stack: [String] = []
    private var text = ""
    private var item: ParsedEpisode?
    private var itemSummaryFromItunes = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes a: [String: String] = [:]) {
        if stack.isEmpty, name == "rss" { sawRSS = true }
        stack.append(name)
        text = ""
        switch name {
        case "item":
            item = ParsedEpisode(); itemSummaryFromItunes = false
        case "enclosure":
            if item != nil, let u = a["url"] {
                item!.enclosureURL = u.trimmingCharacters(in: .whitespacesAndNewlines)
                item!.enclosureType = a["type"] ?? ""
                item!.enclosureLength = Int64(a["length"] ?? "") ?? 0
            }
        case "itunes:image":
            if let h = a["href"], !h.isEmpty { if item != nil { item!.imageURL = h } else { feed.imageURL = h } }
        case "itunes:category":
            if item == nil, let t = a["text"], !t.isEmpty, !feed.categories.contains(t) { feed.categories.append(t) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { text += String(decoding: CDATABlock, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        defer { stack.removeLast(); text = "" }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = stack.count >= 2 ? stack[stack.count - 2] : ""
        if name == "item" {
            if var i = item, !i.enclosureURL.isEmpty {
                if i.guid.isEmpty { i.guid = i.enclosureURL }
                feed.items.append(i)
            }
            item = nil
            return
        }
        if item != nil {
            guard parent == "item" else { return }
            switch name {
            case "title": if item!.title.isEmpty { item!.title = t }
            case "guid": if !t.isEmpty { item!.guid = t }
            case "pubDate", "dc:date": if item!.pubDate == nil { item!.pubDate = PodcastDates.parse(t) }
            case "itunes:duration": item!.duration = PodcastText.parseDuration(t)
            case "description": if !itemSummaryFromItunes, !t.isEmpty { item!.summary = t }
            case "itunes:summary": if !t.isEmpty { item!.summary = t; itemSummaryFromItunes = true }
            case "content:encoded": if item!.summary.isEmpty { item!.summary = t }
            default: break
            }
            return
        }
        switch (name, parent) {
        case ("title", "channel"): if feed.title.isEmpty { feed.title = t }
        case ("link", "channel"): if feed.link.isEmpty { feed.link = t }
        case ("itunes:author", "channel"): if !t.isEmpty { feed.author = t }
        case ("author", "channel"): if feed.author.isEmpty { feed.author = t }
        case ("description", "channel"): if feed.summary.isEmpty { feed.summary = t }
        case ("itunes:summary", "channel"): if !t.isEmpty { feed.summary = t }
        case ("language", "channel"): feed.language = t
        case ("category", "channel"): if !t.isEmpty, !feed.categories.contains(t) { feed.categories.append(t) }
        case ("url", "image"): if fallbackImage.isEmpty { fallbackImage = t }
        default: break
        }
    }
}

// MARK: - Fetching (conditional GET, redirects)

public struct PodcastFetchResult {
    /// nil when the server answered 304 Not Modified.
    public var feed: ParsedFeed?
    public var etag: String
    public var lastModified: String
    /// Set when the server permanently moved the feed (301/308 all the way).
    public var movedTo: URL?
    public var notModified: Bool { feed == nil }
}

private final class RedirectRecorder: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    var target: URL?
    private var allPermanent = true
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if [301, 308].contains(response.statusCode), allPermanent { target = request.url } else { allPermanent = false; target = nil }
        completionHandler(request)
    }
}

public struct PodcastFetcher: Sendable {
    /// Performs a request; returns the data, response and the permanent-redirect target if any. Injectable for tests.
    public typealias Loader = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse, URL?)
    let loader: Loader

    public init(loader: Loader? = nil) {
        self.loader = loader ?? { request in
            let rec = RedirectRecorder()
            let (data, resp) = try await URLSession.shared.data(for: request, delegate: rec)
            guard let http = resp as? HTTPURLResponse else { throw PodcastFeedError.notAFeed }
            return (data, http, rec.target)
        }
    }

    public static func request(for url: URL, etag: String, lastModified: String) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.setValue("application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        r.setValue("Glir/1.0 (podcast reader)", forHTTPHeaderField: "User-Agent")
        if !etag.isEmpty { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if !lastModified.isEmpty { r.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        return r
    }

    public func fetch(_ url: URL, etag: String = "", lastModified: String = "") async throws -> PodcastFetchResult {
        let (data, http, moved) = try await loader(Self.request(for: url, etag: etag, lastModified: lastModified))
        if http.statusCode == 304 { return PodcastFetchResult(feed: nil, etag: etag, lastModified: lastModified, movedTo: moved) }
        guard (200..<300).contains(http.statusCode) else { throw PodcastFeedError.http(http.statusCode) }
        let feed = try PodcastFeedParser.parse(data)
        return PodcastFetchResult(feed: feed,
                                  etag: http.value(forHTTPHeaderField: "ETag") ?? "",
                                  lastModified: http.value(forHTTPHeaderField: "Last-Modified") ?? "",
                                  movedTo: moved)
    }
}

// MARK: - Directory search (Apple's free iTunes Search API: lookup only)

public struct PodcastSearchResult: Equatable {
    public var title: String
    public var author: String
    public var feedURL: String
    public var artworkURL: String
}

public enum PodcastDirectory {
    public static func searchURL(term: String, limit: Int = 25) -> URL? {
        var c = URLComponents(string: "https://itunes.apple.com/search")
        c?.queryItems = [.init(name: "media", value: "podcast"), .init(name: "entity", value: "podcast"),
                         .init(name: "limit", value: String(limit)), .init(name: "term", value: term)]
        return c?.url
    }

    public static func parse(_ data: Data) -> [PodcastSearchResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return results.compactMap { r in
            guard let feed = r["feedUrl"] as? String, !feed.isEmpty, seen.insert(feed).inserted else { return nil }
            let title = (r["collectionName"] as? String) ?? (r["trackName"] as? String) ?? feed
            return PodcastSearchResult(title: title, author: (r["artistName"] as? String) ?? "", feedURL: feed,
                                       artworkURL: (r["artworkUrl600"] as? String) ?? (r["artworkUrl100"] as? String) ?? "")
        }
    }

    public static func search(_ term: String) async throws -> [PodcastSearchResult] {
        guard let url = searchURL(term: term) else { throw PodcastFeedError.badURL }
        let (data, resp) = try await URLSession.shared.data(from: url)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw PodcastFeedError.http(h.statusCode) }
        return parse(data)
    }

    /// A pasted feed address as a fetchable URL: accepts http(s), `feed://`, `itpc://`, `pcast://` and `feed:https://…`.
    /// Returns nil for anything that doesn't look like an address (so it can be treated as a search term).
    public static func normalizedFeedURL(_ input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if lower.hasPrefix("feed:http") || lower.hasPrefix("pcast:http") { s = String(s.drop(while: { $0 != ":" }).dropFirst()) }
        else if let r = ["feed://", "itpc://", "pcast://", "podcast://"].first(where: { lower.hasPrefix($0) }) {
            s = "https://" + String(s.dropFirst(r.count))
        }
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = u.host, host.contains(".") || host == "localhost" || host.allSatisfy({ $0.isNumber || $0 == ":" }) else { return nil }
        return u
    }
}

// MARK: - OPML

public struct OPMLFeed: Equatable {
    public var title: String
    public var feedURL: String
    public var siteURL: String
    public init(title: String, feedURL: String, siteURL: String = "") { self.title = title; self.feedURL = feedURL; self.siteURL = siteURL }
}

public enum OPML {
    public static func parse(_ data: Data) -> [OPMLFeed] {
        final class D: NSObject, XMLParserDelegate {
            var out: [OPMLFeed] = []
            var seen = Set<String>()
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?,
                        attributes a: [String: String] = [:]) {
                guard name.lowercased() == "outline" else { return }
                let lower = Dictionary(a.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { x, _ in x })
                guard let url = lower["xmlurl"]?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty, seen.insert(url).inserted else { return }
                out.append(OPMLFeed(title: lower["text"] ?? lower["title"] ?? "", feedURL: url, siteURL: lower["htmlurl"] ?? ""))
            }
        }
        let d = D()
        let p = XMLParser(data: data)
        p.delegate = d
        p.parse()
        return d.out
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func write(_ feeds: [OPMLFeed], title: String = "Glir Podcast Subscriptions") -> String {
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\">\n  <head><title>\(esc(title))</title></head>\n  <body>\n"
        for f in feeds {
            s += "    <outline type=\"rss\" text=\"\(esc(f.title))\" title=\"\(esc(f.title))\" xmlUrl=\"\(esc(f.feedURL))\""
            if !f.siteURL.isEmpty { s += " htmlUrl=\"\(esc(f.siteURL))\"" }
            s += "/>\n"
        }
        return s + "  </body>\n</opml>\n"
    }
}
