import Foundation

public enum PlaylistFormat: String, CaseIterable {
    case m3u8, m3u, pls, text, itunesXML
    public var fileExtension: String {
        switch self { case .m3u8: return "m3u8"; case .m3u: return "m3u"; case .pls: return "pls"; case .text: return "txt"; case .itunesXML: return "xml" }
    }
    public var displayName: String {
        switch self {
        case .m3u8: return "M3U8 (UTF-8)"; case .m3u: return "M3U"; case .pls: return "PLS"
        case .text: return "Plain Text (tab-delimited)"; case .itunesXML: return "iTunes XML"
        }
    }
}

/// One line of an imported playlist.
public struct PlaylistFileEntry: Equatable {
    public var path: String?       // absolute file path, if the file gave one
    public var title: String
    public var artist: String
    public var duration: Double?
    public init(path: String? = nil, title: String = "", artist: String = "", duration: Double? = nil) {
        self.path = path; self.title = title; self.artist = artist; self.duration = duration
    }
}

public struct ParsedPlaylist: Equatable {
    public var name: String
    public var entries: [PlaylistFileEntry]
}

public enum PlaylistWriter {
    public static func data(_ format: PlaylistFormat, name: String, tracks: [Track], mediaRoot: URL) -> Data {
        func path(_ t: Track) -> String { mediaRoot.appendingPathComponent(t.relativePath).standardizedFileURL.path }
        func display(_ t: Track) -> String { t.artist.isEmpty ? t.title : "\(t.artist) - \(t.title)" }
        func oneLine(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") }
        switch format {
        case .m3u8, .m3u:
            var s = "#EXTM3U\n"
            for t in tracks { s += "#EXTINF:\(Int(t.duration.rounded())),\(oneLine(display(t)))\n\(path(t))\n" }
            if format == .m3u, let d = s.data(using: .isoLatin1) { return d }
            return Data(s.utf8)
        case .pls:
            var s = "[playlist]\n"
            for (i, t) in tracks.enumerated() {
                s += "File\(i + 1)=\(path(t))\nTitle\(i + 1)=\(oneLine(display(t)))\nLength\(i + 1)=\(Int(t.duration.rounded()))\n"
            }
            s += "NumberOfEntries=\(tracks.count)\nVersion=2\n"
            return Data(s.utf8)
        case .text:
            func cell(_ s: String) -> String { s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
            var s = "Name\tArtist\tAlbum\tGenre\tTime\tLocation\n"
            for t in tracks {
                s += [t.title, t.artist, t.album, t.genre, String(Int(t.duration.rounded())), path(t)].map(cell).joined(separator: "\t") + "\n"
            }
            return Data(s.utf8)
        case .itunesXML:
            var p = Playlist(name: name); p.id = 1
            return (try? ITunesXML.data(tracks: tracks, playlists: [.init(playlist: p, trackIds: tracks.compactMap(\.id))], mediaRoot: mediaRoot)) ?? Data()
        }
    }
}

public enum PlaylistParser {
    /// `ext` is the file extension (m3u, m3u8, pls, txt, xml); `baseURL` resolves relative paths (the playlist's folder).
    public static func parse(data: Data, ext: String, name: String, baseURL: URL?) -> [ParsedPlaylist] {
        switch ext.lowercased() {
        case "xml", "plist": return parseITunesXML(data)
        default: break
        }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        switch ext.lowercased() {
        case "pls": return [ParsedPlaylist(name: name, entries: parsePLS(lines, base: baseURL))]
        case "txt", "tsv": return [ParsedPlaylist(name: name, entries: parseText(text, base: baseURL))]
        default: return [ParsedPlaylist(name: name, entries: parseM3U(lines, base: baseURL))]
        }
    }

    static func resolve(_ raw: String, base: URL?) -> String {
        var p = raw
        if p.lowercased().hasPrefix("file://") {
            p = URL(string: p)?.path ?? String(p.dropFirst(7)).removingPercentEncoding ?? p
            if p.hasPrefix("localhost/") { p = "/" + p.dropFirst("localhost/".count) }
        } else if !p.hasPrefix("/"), let b = base {
            p = b.appendingPathComponent(p).standardizedFileURL.path
        }
        return p
    }

    static func splitDisplay(_ s: String) -> (artist: String, title: String) {
        if let r = s.range(of: " - ") { return (String(s[..<r.lowerBound]), String(s[r.upperBound...])) }
        return ("", s)
    }

    static func parseM3U(_ lines: [String], base: URL?) -> [PlaylistFileEntry] {
        var out: [PlaylistFileEntry] = []
        var pending: (Double?, String)?
        for l in lines {
            if l.uppercased().hasPrefix("#EXTINF:") {
                let body = l.dropFirst(8)
                let parts = body.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                let secs = parts.first.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                pending = (secs.flatMap { $0 >= 0 ? $0 : nil }, parts.count > 1 ? String(parts[1]) : "")
            } else if l.hasPrefix("#") {
                continue
            } else {
                var e = PlaylistFileEntry(path: resolve(l, base: base))
                if let p = pending { let d = splitDisplay(p.1); e.artist = d.artist; e.title = d.title; e.duration = p.0 }
                out.append(e); pending = nil
            }
        }
        return out
    }

    static func parsePLS(_ lines: [String], base: URL?) -> [PlaylistFileEntry] {
        var files: [Int: String] = [:], titles: [Int: String] = [:], lens: [Int: Double] = [:]
        for l in lines {
            guard let eq = l.firstIndex(of: "=") else { continue }
            let key = l[..<eq].lowercased(), val = String(l[l.index(after: eq)...])
            func idx(_ prefix: String) -> Int? { key.hasPrefix(prefix) ? Int(key.dropFirst(prefix.count)) : nil }
            if let i = idx("file") { files[i] = val }
            else if let i = idx("title") { titles[i] = val }
            else if let i = idx("length") { lens[i] = Double(val) }
        }
        return files.keys.sorted().map { i in
            let d = splitDisplay(titles[i] ?? "")
            return PlaylistFileEntry(path: resolve(files[i]!, base: base), title: d.title, artist: d.artist,
                                     duration: lens[i].flatMap { $0 >= 0 ? $0 : nil })
        }
    }

    static func parseText(_ text: String, base: URL?) -> [PlaylistFileEntry] {
        var rows = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { $0.components(separatedBy: "\t") }
        guard !rows.isEmpty else { return [] }
        let header = rows[0].map { $0.lowercased() }
        func col(_ names: String...) -> Int? { names.compactMap { header.firstIndex(of: $0) }.first }
        if let nameCol = col("name", "title") {
            rows.removeFirst()
            let artist = col("artist"), time = col("time", "total time"), loc = col("location")
            return rows.map { r in
                func at(_ i: Int?) -> String? { i.flatMap { r.indices.contains($0) ? r[$0] : nil } }
                return PlaylistFileEntry(path: at(loc).flatMap { $0.isEmpty ? nil : resolve($0, base: base) },
                                         title: at(nameCol) ?? "", artist: at(artist) ?? "", duration: at(time).flatMap { Double($0) })
            }
        }
        // no header: one song per line, a path or "Artist - Title"
        return rows.map { r in
            let l = r[0].trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("/") || l.lowercased().hasPrefix("file://") { return PlaylistFileEntry(path: resolve(l, base: base)) }
            let d = splitDisplay(l)
            return PlaylistFileEntry(title: d.title, artist: d.artist)
        }
    }

    /// iTunes / Glir library XML: every user playlist in it (the whole-library "Master" list is skipped).
    static func parseITunesXML(_ data: Data) -> [ParsedPlaylist] {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let tracks = root["Tracks"] as? [String: [String: Any]] else { return [] }
        let lists = root["Playlists"] as? [[String: Any]] ?? []
        func entry(_ id: Int) -> PlaylistFileEntry? {
            guard let t = tracks[String(id)] else { return nil }
            let loc = (t["Location"] as? String).map { resolve($0, base: nil) }
            let ms = (t["Total Time"] as? Int).map { Double($0) / 1000 }
            return PlaylistFileEntry(path: loc, title: t["Name"] as? String ?? "", artist: t["Artist"] as? String ?? "", duration: ms)
        }
        return lists.compactMap { p in
            if p["Master"] as? Bool == true || p["Folder"] as? Bool == true { return nil }
            let items = (p["Playlist Items"] as? [[String: Any]] ?? []).compactMap { ($0["Track ID"] as? Int).flatMap(entry) }
            return ParsedPlaylist(name: p["Name"] as? String ?? "Imported Playlist", entries: items)
        }
    }
}

public enum PlaylistMatcher {
    /// Finds library tracks for entries: by file path first, then title + artist (+ duration within 3 s when both known).
    public static func match(_ entries: [PlaylistFileEntry], library: [Track], mediaRoot: URL)
        -> (matched: [Int64], unmatched: [PlaylistFileEntry]) {
        var byPath: [String: Int64] = [:], byTitle: [String: [Track]] = [:]
        for t in library {
            guard let id = t.id else { continue }
            byPath[mediaRoot.appendingPathComponent(t.relativePath).standardizedFileURL.path.lowercased()] = id
            byTitle[key(t.title, t.artist), default: []].append(t)
        }
        var matched: [Int64] = [], unmatched: [PlaylistFileEntry] = []
        for e in entries {
            if let p = e.path, let id = byPath[URL(fileURLWithPath: p).standardizedFileURL.path.lowercased()] { matched.append(id); continue }
            var title = e.title
            if title.isEmpty, let p = e.path { title = ((p as NSString).lastPathComponent as NSString).deletingPathExtension }
            let cands = byTitle[key(title, e.artist)] ?? (e.artist.isEmpty ? library.filter { DuplicateFinder.normalize($0.title) == DuplicateFinder.normalize(title) } : [])
            let pick = cands.filter { t in e.duration.map { $0 <= 0 || t.duration <= 0 || abs($0 - t.duration) <= 3 } ?? true }
                .sorted { DuplicateFinder.isBetter($0, than: $1) }.first
            if let id = pick?.id { matched.append(id) } else { unmatched.append(e) }
        }
        return (matched, unmatched)
    }
    static func key(_ title: String, _ artist: String) -> String { DuplicateFinder.normalize(title) + "\u{1}" + DuplicateFinder.normalize(artist) }
}
