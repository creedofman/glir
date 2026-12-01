import Foundation

// MARK: - Network seam

public struct LookupRequest {
    public var url: URL
    public var method = "GET"
    public var headers: [String: String] = [:]
    public var body: Data?
    public var timeout: TimeInterval = 10
    public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 10) {
        self.url = url; self.method = method; self.headers = headers; self.body = body; self.timeout = timeout
    }
}

public struct LookupResponse { public var data: Data; public var status: Int
    public init(data: Data, status: Int) { self.data = data; self.status = status }
}

/// All lookup traffic goes through this, so tests (and the demo stub) never touch the network.
public protocol HTTPFetching: Sendable {
    func fetch(_ request: LookupRequest) async throws -> LookupResponse
}

public enum LookupError: Error, LocalizedError {
    case http(Int, String)
    case badResponse(String)
    public var errorDescription: String? {
        switch self {
        case .http(let c, let host): return c == 401 || c == 403 ? "\(host) refused the request (HTTP \(c))" : "\(host) answered HTTP \(c)"
        case .badResponse(let host): return "\(host) sent an unreadable answer"
        }
    }
}

/// Removes secrets from any text that might be shown or logged.
public enum Redact {
    public static func mask(_ s: String, secrets: [String?] = []) -> String {
        var out = s
        for case let sec? in secrets where sec.count >= 4 {
            out = out.replacingOccurrences(of: sec, with: "••••")
            let bare = HardcoverKey.normalize(sec)
            if bare.count >= 4 { out = out.replacingOccurrences(of: bare, with: "••••") }
        }
        if let r = try? NSRegularExpression(pattern: #"(?i)bearer\s+[A-Za-z0-9._\-]+"#) {
            out = r.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "Bearer ••••")
        }
        return out
    }
}

public enum HardcoverKey {
    /// The key may be pasted with or without "Bearer ". Returns the bare token ("" if blank).
    public static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("bearer ") { s = String(s.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        return s
    }
    /// The Authorization header value.
    public static func header(_ raw: String) -> String? {
        let k = normalize(raw)
        return k.isEmpty ? nil : "Bearer " + k
    }
    /// Dev override first (never written anywhere), then the secret store.
    public static func current(store: SecretStore?, env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let e = env["GLIR_HARDCOVER_KEY"], !normalize(e).isEmpty { return normalize(e) }
        if let s = store?.get(SecretKeys.hardcover), !normalize(s).isEmpty { return normalize(s) }
        return nil
    }
}

/// URLSession-backed fetcher.
public final class URLSessionFetcher: HTTPFetching, @unchecked Sendable {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }
    public func fetch(_ r: LookupRequest) async throws -> LookupResponse {
        var req = URLRequest(url: r.url)
        req.httpMethod = r.method; req.httpBody = r.body; req.timeoutInterval = r.timeout
        for (k, v) in r.headers { req.setValue(v, forHTTPHeaderField: k) }
        let (d, resp) = try await session.data(for: req)
        return LookupResponse(data: d, status: (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// At most one request per `minInterval` through this wrapper (one wrapper per provider).
public final class ThrottledFetcher: HTTPFetching, @unchecked Sendable {
    let base: HTTPFetching
    let minInterval: TimeInterval
    private let lock = NSLock()
    private var next = Date.distantPast
    public init(_ base: HTTPFetching, minInterval: TimeInterval = 1.0) { self.base = base; self.minInterval = minInterval }
    private func reserve() -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        let slot = max(Date(), next)
        next = slot.addingTimeInterval(minInterval)
        return slot.timeIntervalSinceNow
    }
    public func fetch(_ r: LookupRequest) async throws -> LookupResponse {
        let wait = reserve()
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        return try await base.fetch(r)
    }
}

/// Serves canned answers from a folder (`GLIR_LOOKUP_STUB`): audible.json, audnexus.json, openlibrary.json,
/// hardcover.json, and cover.jpg for any image request. Used by the demo; tests use `CannedFetcher`.
public struct FixtureFetcher: HTTPFetching {
    public let dir: URL
    public init(directory: URL) { dir = directory }
    public func fetch(_ r: LookupRequest) async throws -> LookupResponse {
        let host = r.url.host ?? ""
        let file: String
        if host.hasPrefix("api.audible") { file = "audible.json" }
        else if host.contains("audnex") { file = "audnexus.json" }
        else if host.hasPrefix("covers.") || r.url.pathExtension.lowercased() == "jpg" { file = "cover.jpg" }
        else if host.contains("openlibrary") { file = "openlibrary.json" }
        else if host.contains("hardcover") { file = "hardcover.json" }
        else { return LookupResponse(data: Data(), status: 404) }
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return LookupResponse(data: Data(), status: 404) }
        return LookupResponse(data: d, status: 200)
    }
}

/// Test double: answers by the first rule whose substring appears in the URL; records every request.
public final class CannedFetcher: HTTPFetching, @unchecked Sendable {
    public var rules: [(match: String, status: Int, data: Data)]
    private let lock = NSLock()
    private var _requests: [LookupRequest] = []
    public var requests: [LookupRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    private func record(_ r: LookupRequest) { lock.lock(); _requests.append(r); lock.unlock() }
    public init(_ rules: [(String, Int, Data)] = []) { self.rules = rules.map { ($0.0, $0.1, $0.2) } }
    public func fetch(_ r: LookupRequest) async throws -> LookupResponse {
        record(r)
        for rule in rules where r.url.absoluteString.contains(rule.match) { return LookupResponse(data: rule.data, status: rule.status) }
        return LookupResponse(data: Data(), status: 404)
    }
}

// MARK: - Model

public enum BookSource: String, CaseIterable, Codable, Sendable {
    case audible, audnexus, hardcover, openLibrary
    public var badge: String {
        switch self { case .audible: return "Audible"; case .audnexus: return "Audnexus"; case .hardcover: return "Hardcover"; case .openLibrary: return "Open Library" }
    }
}

public struct BookQuery: Equatable {
    public var title: String
    public var author: String
    public init(title: String, author: String = "") { self.title = title; self.author = author }
}

public struct BookCandidate: Equatable, Identifiable {
    public var id: String { (sources.first?.rawValue ?? "?") + ":" + (asin ?? title + "|" + (authors.first ?? "")) }
    public var title: String
    public var subtitle: String?
    public var authors: [String] = []
    public var narrators: [String] = []
    public var series: String?
    public var seriesPart: Int?
    public var year: Int?
    public var summary: String?
    public var coverURL: URL?
    public var asin: String?
    public var sources: [BookSource]
    public var score: Double = 0
    public init(title: String, authors: [String] = [], source: BookSource) { self.title = title; self.authors = authors; self.sources = [source] }

    public var author: String { authors.joined(separator: ", ") }
    public var narrator: String { narrators.joined(separator: ", ") }
}

public protocol BookMetadataProvider: Sendable {
    var source: BookSource { get }
    func search(_ q: BookQuery) async throws -> [BookCandidate]
    /// Fills in what the search results lack (called once the user picks a result).
    func detail(_ c: BookCandidate) async throws -> BookCandidate
}
public extension BookMetadataProvider { func detail(_ c: BookCandidate) async throws -> BookCandidate { c } }

// MARK: - Parsing helpers

enum BookJSON {
    static func obj(_ d: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
    static func str(_ v: Any?) -> String? {
        if let s = v as? String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
    static func names(_ v: Any?) -> [String] {
        if let a = v as? [[String: Any]] { return a.compactMap { str($0["name"]) } }
        if let a = v as? [String] { return a.compactMap { str($0) } }
        return []
    }
    /// "1" -> 1, "01" -> 1, "1.5" -> nil (parts between books aren't whole numbers), "Book 2" -> 2.
    static func part(_ v: Any?) -> Int? {
        guard let s = str(v) else { return nil }
        if let d = Double(s) { return d == d.rounded() && d >= 0 && d < 10_000 ? Int(d) : nil }
        if let r = s.range(of: #"\d{1,4}"#, options: .regularExpression) { return Int(s[r]) }
        return nil
    }
    static func year(_ v: Any?) -> Int? {
        guard let s = str(v), s.count >= 4, let y = Int(s.prefix(4)), (1000...2999).contains(y) else { return nil }
        return y
    }
    static func url(_ v: Any?) -> URL? { str(v).flatMap(URL.init(string:)) }
    /// Publisher blurbs are HTML.
    static func plain(_ s: String?) -> String? {
        guard var t = s else { return nil }
        t = t.replacingOccurrences(of: #"(?i)<br\s*/?>|</p>"#, with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (a, b) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        t = t.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

private func clean(_ title: String) -> String {
    title.replacingOccurrences(of: #"\s*\((?:un)?abridged\)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        .trimmingCharacters(in: .whitespaces)
}

// MARK: - Audible (search) + Audnexus (detail)

public struct AudibleProvider: BookMetadataProvider {
    public let source = BookSource.audible
    let fetcher: HTTPFetching
    public init(fetcher: HTTPFetching) { self.fetcher = fetcher }

    static func searchURL(_ q: BookQuery) -> URL {
        var c = URLComponents(string: "https://api.audible.com/1.0/catalog/products")!
        var items = [URLQueryItem(name: "title", value: q.title)]
        if !q.author.isEmpty { items.append(URLQueryItem(name: "author", value: q.author)) }
        items += [URLQueryItem(name: "num_results", value: "10"), URLQueryItem(name: "products_sort_by", value: "Relevance"),
                  URLQueryItem(name: "response_groups", value: "contributors,product_desc,media,product_attrs,series,rating")]
        c.queryItems = items
        return c.url!
    }

    public func search(_ q: BookQuery) async throws -> [BookCandidate] {
        let r = try await fetcher.fetch(LookupRequest(url: Self.searchURL(q), headers: ["User-Agent": BookLookupService.userAgent]))
        guard r.status == 200 else { throw LookupError.http(r.status, "Audible") }
        return try Self.parseSearch(r.data)
    }

    public static func parseSearch(_ d: Data) throws -> [BookCandidate] {
        guard let root = BookJSON.obj(d), let products = root["products"] as? [[String: Any]] else { throw LookupError.badResponse("Audible") }
        return products.compactMap { p in
            guard let title = BookJSON.str(p["title"]) else { return nil }
            var c = BookCandidate(title: clean(title), authors: BookJSON.names(p["authors"]), source: .audible)
            c.subtitle = BookJSON.str(p["subtitle"])
            c.narrators = BookJSON.names(p["narrators"])
            c.asin = BookJSON.str(p["asin"])
            if let s = (p["series"] as? [[String: Any]])?.first {
                c.series = BookJSON.str(s["title"]); c.seriesPart = BookJSON.part(s["sequence"])
            }
            c.year = BookJSON.year(p["release_date"]) ?? BookJSON.year(p["issue_date"])
            c.summary = BookJSON.plain(BookJSON.str(p["publisher_summary"]))
            if let imgs = p["product_images"] as? [String: Any] {
                let best = imgs.keys.compactMap { Int($0) }.max()
                c.coverURL = best.flatMap { BookJSON.url(imgs[String($0)]) }
            }
            return c
        }
    }

    public func detail(_ c: BookCandidate) async throws -> BookCandidate {
        guard let asin = c.asin, asin.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else { return c }
        var u = URLComponents(string: "https://api.audnex.us/books/\(asin)")!
        u.queryItems = [URLQueryItem(name: "region", value: "us")]
        let r = try await fetcher.fetch(LookupRequest(url: u.url!, headers: ["User-Agent": BookLookupService.userAgent]))
        guard r.status == 200 else { throw LookupError.http(r.status, "Audnexus") }
        return try Self.mergeAudnexus(r.data, into: c)
    }

    public static func mergeAudnexus(_ d: Data, into c: BookCandidate) throws -> BookCandidate {
        guard let b = BookJSON.obj(d) else { throw LookupError.badResponse("Audnexus") }
        var o = c
        if !o.sources.contains(.audnexus) { o.sources.append(.audnexus) }
        let authors = BookJSON.names(b["authors"]); if !authors.isEmpty { o.authors = authors }
        let narr = BookJSON.names(b["narrators"]); if !narr.isEmpty { o.narrators = narr }
        if let s = b["seriesPrimary"] as? [String: Any], let name = BookJSON.str(s["name"]) {
            o.series = name; o.seriesPart = BookJSON.part(s["position"]) ?? o.seriesPart
        }
        o.year = BookJSON.year(b["releaseDate"]) ?? o.year
        if let s = BookJSON.plain(BookJSON.str(b["summary"]) ?? BookJSON.str(b["description"])) { o.summary = s }
        if let u = BookJSON.url(b["image"]) { o.coverURL = u }
        if o.subtitle == nil { o.subtitle = BookJSON.str(b["subtitle"]) }
        return o
    }
}

// MARK: - Open Library

public struct OpenLibraryProvider: BookMetadataProvider {
    public let source = BookSource.openLibrary
    let fetcher: HTTPFetching
    public init(fetcher: HTTPFetching) { self.fetcher = fetcher }

    public func search(_ q: BookQuery) async throws -> [BookCandidate] {
        var c = URLComponents(string: "https://openlibrary.org/search.json")!
        var items = [URLQueryItem(name: "title", value: q.title)]
        if !q.author.isEmpty { items.append(URLQueryItem(name: "author", value: q.author)) }
        items += [URLQueryItem(name: "limit", value: "10"),
                  URLQueryItem(name: "fields", value: "key,title,subtitle,author_name,first_publish_year,cover_i,first_sentence")]
        c.queryItems = items
        let r = try await fetcher.fetch(LookupRequest(url: c.url!, headers: ["User-Agent": BookLookupService.userAgent]))
        guard r.status == 200 else { throw LookupError.http(r.status, "Open Library") }
        return try Self.parse(r.data)
    }

    public static func parse(_ d: Data) throws -> [BookCandidate] {
        guard let root = BookJSON.obj(d), let docs = root["docs"] as? [[String: Any]] else { throw LookupError.badResponse("Open Library") }
        return docs.compactMap { doc in
            guard let title = BookJSON.str(doc["title"]) else { return nil }
            var c = BookCandidate(title: title, authors: BookJSON.names(doc["author_name"]), source: .openLibrary)
            c.subtitle = BookJSON.str(doc["subtitle"])
            c.year = BookJSON.year(doc["first_publish_year"])
            if let id = (doc["cover_i"] as? NSNumber)?.intValue { c.coverURL = URL(string: "https://covers.openlibrary.org/b/id/\(id)-L.jpg") }
            return c
        }
    }
}

// MARK: - Hardcover (GraphQL; only with a key)

public struct HardcoverProvider: BookMetadataProvider {
    public let source = BookSource.hardcover
    let fetcher: HTTPFetching
    let key: @Sendable () -> String?
    public init(fetcher: HTTPFetching, key: @escaping @Sendable () -> String?) { self.fetcher = fetcher; self.key = key }

    static let query = "query($q: String!) { search(query: $q, query_type: \"Book\", per_page: 10) { results } }"

    public func search(_ q: BookQuery) async throws -> [BookCandidate] {
        guard let auth = key().flatMap(HardcoverKey.header) else { throw LookupError.http(401, "Hardcover (no key)") }
        let text = q.author.isEmpty ? q.title : q.title + " " + q.author
        let body = try JSONSerialization.data(withJSONObject: ["query": Self.query, "variables": ["q": text]])
        let r = try await fetcher.fetch(LookupRequest(url: URL(string: "https://api.hardcover.app/v1/graphql")!, method: "POST",
            headers: ["Authorization": auth, "Content-Type": "application/json", "User-Agent": BookLookupService.userAgent], body: body))
        guard r.status == 200 else { throw LookupError.http(r.status, "Hardcover") }
        return try Self.parse(r.data)
    }

    public static func parse(_ d: Data) throws -> [BookCandidate] {
        guard let root = BookJSON.obj(d) else { throw LookupError.badResponse("Hardcover") }
        if let errs = root["errors"] as? [[String: Any]], !errs.isEmpty { throw LookupError.badResponse("Hardcover") }
        var results = ((root["data"] as? [String: Any])?["search"] as? [String: Any])?["results"]
        if let s = results as? String, let sd = s.data(using: .utf8) { results = try? JSONSerialization.jsonObject(with: sd) }
        guard let res = results as? [String: Any], let hits = res["hits"] as? [[String: Any]] else { throw LookupError.badResponse("Hardcover") }
        return hits.compactMap { h in
            guard let doc = h["document"] as? [String: Any], let title = BookJSON.str(doc["title"]) else { return nil }
            var c = BookCandidate(title: title, authors: BookJSON.names(doc["author_names"]), source: .hardcover)
            c.subtitle = BookJSON.str(doc["subtitle"])
            c.year = BookJSON.year(doc["release_year"]) ?? BookJSON.year(doc["release_date"])
            c.summary = BookJSON.plain(BookJSON.str(doc["description"]))
            if let img = doc["image"] as? [String: Any] { c.coverURL = BookJSON.url(img["url"]) }
            else { c.coverURL = BookJSON.url(doc["image"]) }
            if let s = (doc["series_names"] as? [String])?.first { c.series = s }
            c.seriesPart = BookJSON.part(doc["featured_series_position"])
            if c.series == nil, let fs = doc["featured_series"] as? [String: Any] {
                c.series = BookJSON.str((fs["series"] as? [String: Any])?["name"]); c.seriesPart = BookJSON.part(fs["position"]) ?? c.seriesPart
            }
            return c
        }
    }
}

// MARK: - Merge, ranking, matching

public enum BookRanking {
    static func strip(_ s: String) -> String {
        s.replacingOccurrences(of: #"^\s*(the|a|an)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// 0…1 title similarity, also trying "title: subtitle".
    public static func titleSimilarity(_ query: String, _ c: BookCandidate) -> Double {
        let q = strip(query)
        var best = LookupMatcher.similarity(q, strip(c.title))
        if let sub = c.subtitle { best = max(best, LookupMatcher.similarity(q, strip(c.title) + " " + sub)) }
        return best
    }

    public static func authorMatches(_ query: String, _ authors: [String]) -> Bool {
        func flip(_ s: String) -> String {   // "Sanderson, Brandon" -> "Brandon Sanderson"
            let p = s.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return p.count == 2 ? p[1] + " " + p[0] : s
        }
        let q = LookupMatcher.normalize(flip(query))
        guard !q.isEmpty else { return false }
        for a in authors {
            let n = LookupMatcher.normalize(flip(a))
            if n.isEmpty { continue }
            if LookupMatcher.similarity(q, n) >= 0.8 { return true }
            // "Last, First" vs "First Last"; or the same surname and first initial
            let qs = q.split(separator: " "), ns = n.split(separator: " ")
            if let ql = qs.last, let nl = ns.last, ql == nl, qs.first?.first == ns.first?.first { return true }
        }
        return false
    }

    public static func score(_ q: BookQuery, _ c: BookCandidate) -> Double {
        let t = titleSimilarity(q.title, c)
        guard !q.author.isEmpty else { return t }
        let a = c.authors.map { LookupMatcher.similarity(q.author, $0) }.max() ?? 0
        return 0.7 * t + 0.3 * a
    }

    static func key(_ c: BookCandidate) -> String {
        LookupMatcher.normalize(c.title) + "|" + LookupMatcher.normalize(c.authors.first.map { $0.split(separator: " ").last.map(String.init) ?? $0 } ?? "")
    }

    /// Same book from several providers becomes one result (richest fields win, earlier providers first).
    public static func merge(_ lists: [[BookCandidate]], query q: BookQuery) -> [BookCandidate] {
        var out: [BookCandidate] = []
        var index: [String: Int] = [:]
        for list in lists {
            for c in list {
                let k = key(c)
                if let i = index[k] {
                    var m = out[i]
                    for s in c.sources where !m.sources.contains(s) { m.sources.append(s) }
                    if m.narrators.isEmpty { m.narrators = c.narrators }
                    if m.series == nil { m.series = c.series; m.seriesPart = c.seriesPart }
                    if m.year == nil { m.year = c.year }
                    if m.summary == nil { m.summary = c.summary }
                    if m.coverURL == nil { m.coverURL = c.coverURL }
                    if m.subtitle == nil { m.subtitle = c.subtitle }
                    out[i] = m
                } else { index[k] = out.count; out.append(c) }
            }
        }
        for i in out.indices { out[i].score = score(q, out[i]) }
        // stable sort, best first
        return out.enumerated().sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }.map(\.element)
    }

    public static let autoThreshold = 0.85

    /// Batch mode: the top result, only when its title is ≥0.85 similar AND an author matches.
    public static func autoPick(_ q: BookQuery, _ candidates: [BookCandidate]) -> BookCandidate? {
        guard let top = candidates.first else { return nil }
        guard titleSimilarity(q.title, top) >= autoThreshold, authorMatches(q.author, top.authors) else { return nil }
        return top
    }
}

// MARK: - Service

public struct ProviderStatus: Equatable {
    public var source: BookSource
    public var count: Int
    public var error: String?
}

public struct BookSearchOutcome {
    public var candidates: [BookCandidate]
    public var statuses: [ProviderStatus]
    /// "Audible: 8 · Open Library: failed (HTTP 503)"
    public var summary: String {
        statuses.map { st in st.error.map { e in "\(st.source.badge): \(e)" } ?? "\(st.source.badge): \(st.count)" }.joined(separator: " · ")
    }
}

public final class BookLookupService: @unchecked Sendable {
    public static let userAgent = "Glir/1.0 (contact via github.com/creedofman/glir)"
    public let providers: [BookMetadataProvider]
    let fetcher: HTTPFetching
    let secrets: [String?]

    public init(providers: [BookMetadataProvider], fetcher: HTTPFetching, secretsToMask: [String?] = []) {
        self.providers = providers; self.fetcher = fetcher; self.secrets = secretsToMask
    }

    /// Order: Audible/Audnexus, Hardcover (only when a key exists), Open Library. Each provider gets its own 1 req/s throttle.
    public static func standard(fetcher: HTTPFetching, secretStore: SecretStore?, env: [String: String] = ProcessInfo.processInfo.environment,
                                interval: TimeInterval = 1.0) -> BookLookupService {
        func t() -> HTTPFetching { ThrottledFetcher(fetcher, minInterval: interval) }
        var ps: [BookMetadataProvider] = [AudibleProvider(fetcher: t())]
        let key = HardcoverKey.current(store: secretStore, env: env)
        if key != nil { ps.append(HardcoverProvider(fetcher: t(), key: { HardcoverKey.current(store: secretStore, env: env) })) }
        ps.append(OpenLibraryProvider(fetcher: t()))
        return BookLookupService(providers: ps, fetcher: fetcher, secretsToMask: [key])
    }

    public func search(_ q: BookQuery) async -> BookSearchOutcome {
        struct Part { var index: Int; var source: BookSource; var list: [BookCandidate]; var error: String? }
        let secrets = self.secrets
        let parts = await withTaskGroup(of: Part.self) { group -> [Part] in
            for index in 0..<providers.count {
                let p = providers[index]
                let source = p.source
                group.addTask {
                    do { return Part(index: index, source: source, list: try await p.search(q), error: nil) }
                    catch { return Part(index: index, source: source, list: [], error: Redact.mask(Self.describe(error), secrets: secrets)) }
                }
            }
            var all: [Part] = []
            for await r in group { all.append(r) }
            return all.sorted { $0.index < $1.index }
        }
        let statuses = parts.map { ProviderStatus(source: $0.source, count: $0.list.count, error: $0.error) }
        return BookSearchOutcome(candidates: BookRanking.merge(parts.map(\.list), query: q), statuses: statuses)
    }

    static func describe(_ e: Error) -> String {
        if let u = e as? URLError { return u.code == .timedOut ? "timed out" : "network error" }
        return (e as? LocalizedError)?.errorDescription ?? "failed"
    }

    /// Adds provider detail (Audnexus for Audible results). A failure leaves the candidate as it was.
    public func detail(_ c: BookCandidate) async -> BookCandidate {
        guard let p = providers.first(where: { c.sources.contains($0.source) }) else { return c }
        return (try? await p.detail(c)) ?? c
    }

    /// Cover bytes, only if they look like a JPEG or PNG.
    public func cover(_ url: URL) async -> Data? {
        guard let r = try? await fetcher.fetch(LookupRequest(url: url, headers: ["User-Agent": Self.userAgent])), r.status == 200 else { return nil }
        return Self.isImage(r.data) ? r.data : nil
    }
    public static func isImage(_ d: Data) -> Bool {
        d.count > 16 && ((d[0] == 0xFF && d[1] == 0xD8) || (d[0] == 0x89 && d[1] == 0x50))
    }
}

// MARK: - Diff & apply

public enum BookField: String, CaseIterable {
    case title, author, narrator, series, seriesPart, year, description, cover
    public var label: String {
        switch self {
        case .title: return "Title"; case .author: return "Author"; case .narrator: return "Narrator"; case .series: return "Series"
        case .seriesPart: return "Series part"; case .year: return "Year"; case .description: return "Description"; case .cover: return "Cover"
        }
    }
}

public struct FieldDiff: Equatable {
    public var field: BookField
    public var before: String
    public var after: String
    /// The candidate has a value for this field.
    public var available: Bool
    public var changed: Bool { available && before != after }
}

public enum BookDiff {
    public static func compute(track t: Track, candidate c: BookCandidate, currentHasCover: Bool, newCover: Bool) -> [FieldDiff] {
        func d(_ f: BookField, _ b: String, _ a: String?) -> FieldDiff { FieldDiff(field: f, before: b, after: a ?? "", available: !(a ?? "").isEmpty) }
        let author = t.albumArtist.isEmpty ? t.artist : t.albumArtist
        let before = t.album.isEmpty ? t.title : t.album
        return [
            d(.title, before, c.title),
            d(.author, author, c.author),
            d(.narrator, t.narrator, c.narrator),
            d(.series, t.series, c.series),
            d(.seriesPart, t.seriesPart.map(String.init) ?? "", c.seriesPart.map(String.init)),
            d(.year, t.year.map(String.init) ?? "", c.year.map(String.init)),
            d(.description, t.comment, c.summary),
            FieldDiff(field: .cover, before: currentHasCover ? "Current cover" : "None", after: newCover ? "New cover" : "", available: newCover),
        ]
    }

    /// The edit for one file of a book. `singleFile`: the book is one file, so the file's own title follows the book's.
    public static func edit(for t: Track, candidate c: BookCandidate, fields: Set<BookField>, cover: Data?, singleFile: Bool, relocate: Bool) -> TrackEdit {
        var e = TrackEdit()
        e.relocate = relocate
        if fields.contains(.title), !c.title.isEmpty {
            let oldBook = t.album.isEmpty ? t.title : t.album
            e.album = c.title
            if singleFile || t.title == oldBook || t.title.isEmpty { e.title = c.title }
        }
        if fields.contains(.author), !c.author.isEmpty { e.artist = c.author; e.albumArtist = c.author }
        if fields.contains(.narrator), !c.narrator.isEmpty { e.narrator = c.narrator }
        if fields.contains(.series), let s = c.series { e.series = s }
        if fields.contains(.seriesPart), let p = c.seriesPart { e.seriesPart = .some(p) }
        if fields.contains(.year), let y = c.year { e.year = .some(y) }
        if fields.contains(.description), let s = c.summary { e.comment = s }
        if fields.contains(.cover), let cover { e.artwork = .set(cover) }
        return e
    }

    /// Inference for the query fields: tags first, then the path.
    public static func query(for t: Track, mediaRoot: URL?) -> BookQuery {
        let inferred = mediaRoot.map { PathInference.infer(url: $0.appendingPathComponent(t.relativePath)) }
        let title = !t.album.isEmpty ? t.album : (!t.title.isEmpty ? t.title : (inferred?.album ?? inferred?.title ?? ""))
        let author = !t.albumArtist.isEmpty ? t.albumArtist : (!t.artist.isEmpty ? t.artist : (inferred?.author ?? ""))
        return BookQuery(title: title, author: author)
    }

    /// Selected files grouped into books (by author + album), in first-seen order.
    public static func books(_ tracks: [Track]) -> [[Track]] {
        var order: [String] = [], groups: [String: [Track]] = [:]
        for t in tracks {
            let k = albumKey(t)
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(t)
        }
        return order.map { AudiobookPlanner.ordered(groups[$0]!) }
    }
}
