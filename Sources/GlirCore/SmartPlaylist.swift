import Foundation

// MARK: - Rule model

public enum SmartField: String, Codable, CaseIterable {
    case title, artist, album, albumArtist, genre, composer, comment
    case year, trackNumber, rating, playCount, skipCount, duration, bitrate
    case lastPlayed, dateAdded
    case kind, checked, playlist

    public enum ValueType { case text, number, date, kind, bool, playlist }
    public var type: ValueType {
        switch self {
        case .title, .artist, .album, .albumArtist, .genre, .composer, .comment: return .text
        case .year, .trackNumber, .rating, .playCount, .skipCount, .duration, .bitrate: return .number
        case .lastPlayed, .dateAdded: return .date
        case .kind: return .kind
        case .checked: return .bool
        case .playlist: return .playlist
        }
    }
    public var label: String {
        switch self {
        case .title: return "Name"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album Artist"
        case .genre: return "Genre"
        case .composer: return "Composer"
        case .comment: return "Comments"
        case .year: return "Year"
        case .trackNumber: return "Track Number"
        case .rating: return "Rating"
        case .playCount: return "Plays"
        case .skipCount: return "Skips"
        case .duration: return "Time"
        case .bitrate: return "Bit Rate"
        case .lastPlayed: return "Last Played"
        case .dateAdded: return "Date Added"
        case .kind: return "Kind"
        case .checked: return "Checked"
        case .playlist: return "Playlist"
        }
    }
}

public enum SmartOperator: String, Codable, CaseIterable {
    case contains, doesNotContain, `is`, isNot, startsWith, endsWith
    case greaterThan, lessThan, inRange
    case after, before
    case inTheLast, notInTheLast
    case isTrue, isFalse

    public var label: String {
        switch self {
        case .contains: return "contains"
        case .doesNotContain: return "does not contain"
        case .is: return "is"
        case .isNot: return "is not"
        case .startsWith: return "starts with"
        case .endsWith: return "ends with"
        case .greaterThan: return "is greater than"
        case .lessThan: return "is less than"
        case .inRange: return "is in the range"
        case .after: return "is after"
        case .before: return "is before"
        case .inTheLast: return "is in the last"
        case .notInTheLast: return "is not in the last"
        case .isTrue: return "is true"
        case .isFalse: return "is false"
        }
    }
}

public enum SmartTimeUnit: String, Codable, CaseIterable {
    case days, weeks, months
    public var label: String { rawValue }
}

extension SmartField {
    public var operators: [SmartOperator] {
        switch type {
        case .text: return [.contains, .doesNotContain, .is, .isNot, .startsWith, .endsWith]
        case .number: return [.is, .isNot, .greaterThan, .lessThan, .inRange]
        case .date: return [.is, .isNot, .after, .before, .inTheLast, .notInTheLast, .inRange]
        case .kind, .playlist: return [.is, .isNot]
        case .bool: return [.isTrue, .isFalse]
        }
    }
}

/// One condition. Which value fields matter depends on the field's type and the operator.
public struct SmartRule: Codable, Equatable {
    public var field: SmartField
    public var op: SmartOperator
    public var text: String = ""          // text fields; `kind` ("music"/"audiobook")
    public var number: Double = 0         // numbers (rating is 0–100, duration in seconds)
    public var number2: Double = 0        // upper bound of a range
    public var date: Date = Date(timeIntervalSince1970: 0)
    public var date2: Date = Date(timeIntervalSince1970: 0)
    public var amount: Int = 1            // "in the last N …"
    public var unit: SmartTimeUnit = .days
    public var playlistId: Int64 = 0

    public init(_ field: SmartField, _ op: SmartOperator) { self.field = field; self.op = op }

    public static func text(_ f: SmartField, _ op: SmartOperator, _ s: String) -> SmartRule {
        var r = SmartRule(f, op); r.text = s; return r
    }
    public static func number(_ f: SmartField, _ op: SmartOperator, _ n: Double, _ n2: Double = 0) -> SmartRule {
        var r = SmartRule(f, op); r.number = n; r.number2 = n2; return r
    }
    public static func last(_ f: SmartField, _ n: Int, _ u: SmartTimeUnit, op: SmartOperator = .inTheLast) -> SmartRule {
        var r = SmartRule(f, op); r.amount = n; r.unit = u; return r
    }

    private enum CodingKeys: String, CodingKey { case field, op, text, number, number2, date, date2, amount, unit, playlistId }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        field = try c.decode(SmartField.self, forKey: .field)
        op = try c.decode(SmartOperator.self, forKey: .op)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        number = try c.decodeIfPresent(Double.self, forKey: .number) ?? 0
        number2 = try c.decodeIfPresent(Double.self, forKey: .number2) ?? 0
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date(timeIntervalSince1970: 0)
        date2 = try c.decodeIfPresent(Date.self, forKey: .date2) ?? Date(timeIntervalSince1970: 0)
        amount = try c.decodeIfPresent(Int.self, forKey: .amount) ?? 1
        unit = try c.decodeIfPresent(SmartTimeUnit.self, forKey: .unit) ?? .days
        playlistId = try c.decodeIfPresent(Int64.self, forKey: .playlistId) ?? 0
    }
}

/// A rule or a nested group of rules.
public indirect enum SmartNode: Codable, Equatable {
    case rule(SmartRule)
    case group(SmartGroup)

    private enum CodingKeys: String, CodingKey { case rule, group }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        if let r = try c.decodeIfPresent(SmartRule.self, forKey: .rule) { self = .rule(r) }
        else { self = .group(try c.decode(SmartGroup.self, forKey: .group)) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        switch self {
        case .rule(let r): try c.encode(r, forKey: .rule)
        case .group(let g): try c.encode(g, forKey: .group)
        }
    }
}

public struct SmartGroup: Codable, Equatable {
    public var matchAll: Bool
    public var nodes: [SmartNode]
    public init(matchAll: Bool = true, nodes: [SmartNode] = []) { self.matchAll = matchAll; self.nodes = nodes }
}

public enum SmartLimitUnit: String, Codable, CaseIterable {
    case songs, minutes, hours, megabytes, gigabytes
    public var label: String {
        switch self {
        case .songs: return "items"
        case .minutes: return "minutes"
        case .hours: return "hours"
        case .megabytes: return "MB"
        case .gigabytes: return "GB"
        }
    }
}

public enum SmartSelection: String, Codable, CaseIterable {
    case random, mostPlayed, leastPlayed, highestRated, lowestRated
    case mostRecentlyAdded, leastRecentlyAdded, mostRecentlyPlayed, leastRecentlyPlayed
    case title, artist, album
    public var label: String {
        switch self {
        case .random: return "random"
        case .mostPlayed: return "most often played"
        case .leastPlayed: return "least often played"
        case .highestRated: return "highest rated"
        case .lowestRated: return "lowest rated"
        case .mostRecentlyAdded: return "most recently added"
        case .leastRecentlyAdded: return "least recently added"
        case .mostRecentlyPlayed: return "most recently played"
        case .leastRecentlyPlayed: return "least recently played"
        case .title: return "name"
        case .artist: return "artist"
        case .album: return "album"
        }
    }
}

public struct SmartLimit: Codable, Equatable {
    public var value: Double
    public var unit: SmartLimitUnit
    public var selectedBy: SmartSelection
    public init(value: Double, unit: SmartLimitUnit = .songs, selectedBy: SmartSelection = .random) {
        self.value = value; self.unit = unit; self.selectedBy = selectedBy
    }
}

public struct SmartPlaylist: Codable, Equatable {
    public var rules: SmartGroup
    public var limit: SmartLimit?
    public var matchOnlyChecked: Bool
    public var liveUpdating: Bool

    public init(rules: SmartGroup = SmartGroup(), limit: SmartLimit? = nil,
                matchOnlyChecked: Bool = false, liveUpdating: Bool = true) {
        self.rules = rules; self.limit = limit
        self.matchOnlyChecked = matchOnlyChecked; self.liveUpdating = liveUpdating
    }
}

// MARK: - Evaluation

public struct SmartContext {
    public var now: Date
    public var calendar: Calendar
    /// Track ids in a given playlist (for the "Playlist is …" rule).
    public var membership: (Int64) -> Set<Int64>
    public init(now: Date = Date(), calendar: Calendar = .current, membership: @escaping (Int64) -> Set<Int64> = { _ in [] }) {
        self.now = now; self.calendar = calendar; self.membership = membership
    }
}

public enum SmartEvaluator {
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    public static func matches(_ t: Track, _ node: SmartNode, _ ctx: SmartContext) -> Bool {
        switch node {
        case .rule(let r): return matches(t, r, ctx)
        case .group(let g): return matches(t, g, ctx)
        }
    }

    /// An empty group matches everything.
    public static func matches(_ t: Track, _ g: SmartGroup, _ ctx: SmartContext) -> Bool {
        if g.nodes.isEmpty { return true }
        return g.matchAll ? g.nodes.allSatisfy { matches(t, $0, ctx) } : g.nodes.contains { matches(t, $0, ctx) }
    }

    public static func matches(_ t: Track, _ r: SmartRule, _ ctx: SmartContext) -> Bool {
        switch r.field.type {
        case .text: return matchText(textValue(t, r.field), r)
        case .number: return matchNumber(numberValue(t, r.field), r)
        case .date: return matchDate(r.field == .lastPlayed ? t.lastPlayed : t.dateAdded, r, ctx)
        case .kind:
            let eq = t.mediaKind == r.text
            return r.op == .isNot ? !eq : eq
        case .bool:
            return r.op == .isFalse ? !t.enabled : t.enabled
        case .playlist:
            let inList = t.id.map { ctx.membership(r.playlistId).contains($0) } ?? false
            return r.op == .isNot ? !inList : inList
        }
    }

    static func textValue(_ t: Track, _ f: SmartField) -> String {
        switch f {
        case .title: return t.title
        case .artist: return t.artist
        case .album: return t.album
        case .albumArtist: return t.albumArtist
        case .genre: return t.genre
        case .composer: return t.composer
        case .comment: return t.comment
        default: return ""
        }
    }

    static func numberValue(_ t: Track, _ f: SmartField) -> Double {
        switch f {
        case .year: return Double(t.year ?? 0)
        case .trackNumber: return Double(t.trackNumber ?? 0)
        case .rating: return Double(t.rating)
        case .playCount: return Double(t.playCount)
        case .skipCount: return Double(t.skipCount)
        case .duration: return t.duration
        case .bitrate: return Double(t.bitrate)
        default: return 0
        }
    }

    static func matchText(_ value: String, _ r: SmartRule) -> Bool {
        let v = fold(value), q = fold(r.text)
        switch r.op {
        case .contains: return v.contains(q)
        case .doesNotContain: return !v.contains(q)
        case .is: return v == q
        case .isNot: return v != q
        case .startsWith: return v.hasPrefix(q)
        case .endsWith: return v.hasSuffix(q)
        default: return false
        }
    }

    static func matchNumber(_ v: Double, _ r: SmartRule) -> Bool {
        switch r.op {
        case .is: return v == r.number
        case .isNot: return v != r.number
        case .greaterThan: return v > r.number
        case .lessThan: return v < r.number
        case .inRange: return v >= min(r.number, r.number2) && v <= max(r.number, r.number2)
        default: return false
        }
    }

    static func matchDate(_ v: Date?, _ r: SmartRule, _ ctx: SmartContext) -> Bool {
        let cal = ctx.calendar
        switch r.op {
        case .inTheLast, .notInTheLast:
            let comp: DateComponents
            switch r.unit {
            case .days: comp = DateComponents(day: -r.amount)
            case .weeks: comp = DateComponents(day: -7 * r.amount)
            case .months: comp = DateComponents(month: -r.amount)
            }
            let cutoff = cal.date(byAdding: comp, to: ctx.now) ?? ctx.now
            let inside = v.map { $0 >= cutoff && $0 <= ctx.now } ?? false
            return r.op == .inTheLast ? inside : !inside
        case .is, .isNot:
            let same = v.map { cal.isDate($0, inSameDayAs: r.date) } ?? false
            return r.op == .is ? same : !same
        case .after:
            guard let v else { return false }
            return v >= cal.startOfDay(for: r.date).addingTimeInterval(86400)
        case .before:
            guard let v else { return false }
            return v < cal.startOfDay(for: r.date)
        case .inRange:
            guard let v else { return false }
            let lo = cal.startOfDay(for: min(r.date, r.date2))
            let hi = cal.startOfDay(for: max(r.date, r.date2)).addingTimeInterval(86400)
            return v >= lo && v < hi
        default: return false
        }
    }

    // MARK: Selection & limits

    /// Tracks of the playlist, in order. `tracks` should be in library order.
    public static func evaluate<G: RandomNumberGenerator>(_ smart: SmartPlaylist, tracks: [Track], context: SmartContext,
                                                         using rng: inout G) -> [Track] {
        var list = tracks.filter { matches($0, smart.rules, context) }
        if smart.matchOnlyChecked { list = list.filter(\.enabled) }
        guard let limit = smart.limit, limit.value > 0 else { return list }
        list = ordered(list, by: limit.selectedBy, using: &rng)
        var out: [Track] = []
        var used = 0.0
        for t in list {
            let cost: Double
            switch limit.unit {
            case .songs: cost = 1
            case .minutes: cost = t.duration / 60
            case .hours: cost = t.duration / 3600
            case .megabytes: cost = Double(t.fileSize) / 1_000_000
            case .gigabytes: cost = Double(t.fileSize) / 1_000_000_000
            }
            if used + cost > limit.value { continue }   // skip what doesn't fit, keep filling
            out.append(t)
            used += cost
        }
        return out
    }

    public static func evaluate(_ smart: SmartPlaylist, tracks: [Track], context: SmartContext) -> [Track] {
        var rng = SystemRandomNumberGenerator()
        return evaluate(smart, tracks: tracks, context: context, using: &rng)
    }

    static func ordered<G: RandomNumberGenerator>(_ list: [Track], by s: SmartSelection, using rng: inout G) -> [Track] {
        func sorted(_ less: (Track, Track) -> Bool) -> [Track] {
            // stable on ties: library order
            list.enumerated().sorted { a, b in
                if less(a.element, b.element) { return true }
                if less(b.element, a.element) { return false }
                return a.offset < b.offset
            }.map(\.element)
        }
        let never = Date.distantPast
        switch s {
        case .random: return list.shuffled(using: &rng)
        case .mostPlayed: return sorted { $0.playCount > $1.playCount }
        case .leastPlayed: return sorted { $0.playCount < $1.playCount }
        case .highestRated: return sorted { $0.rating > $1.rating }
        case .lowestRated: return sorted { $0.rating < $1.rating }
        case .mostRecentlyAdded: return sorted { $0.dateAdded > $1.dateAdded }
        case .leastRecentlyAdded: return sorted { $0.dateAdded < $1.dateAdded }
        case .mostRecentlyPlayed: return sorted { ($0.lastPlayed ?? never) > ($1.lastPlayed ?? never) }
        case .leastRecentlyPlayed: return sorted { ($0.lastPlayed ?? never) < ($1.lastPlayed ?? never) }
        case .title: return sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        case .album: return sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        }
    }
}

// MARK: - Playlist tree & resolution

public enum PlaylistResolver {
    public static func children(of parent: Int64?, in all: [Playlist]) -> [Playlist] {
        all.filter { $0.parentId == parent }
    }

    public static func descendants(of id: Int64, in all: [Playlist]) -> [Int64] {
        var out: [Int64] = []
        var seen: Set<Int64> = [id]
        var queue = [id]
        while let cur = queue.popLast() {
            for p in all where p.parentId == cur {
                guard let pid = p.id, seen.insert(pid).inserted else { continue }
                out.append(pid)
                queue.append(pid)
            }
        }
        return out
    }

    /// A playlist may only go into a folder, never into itself or its own descendants.
    public static func canMove(_ id: Int64, toParent parent: Int64?, in all: [Playlist]) -> Bool {
        guard let parent else { return true }
        guard parent != id, let target = all.first(where: { $0.id == parent }), target.isFolder else { return false }
        return !descendants(of: id, in: all).contains(parent)
    }

    /// Track ids for every playlist: manual lists as stored; smart lists evaluated; folders = their children's
    /// contents in order, without duplicates.
    public static func resolve<G: RandomNumberGenerator>(playlists: [Playlist], manual: [Int64: [Int64]], tracks: [Track],
                                                         now: Date = Date(), calendar: Calendar = .current,
                                                         using rng: inout G) -> [Int64: [Int64]] {
        var out: [Int64: [Int64]] = [:]
        var inProgress: Set<Int64> = []
        let byId = Dictionary(uniqueKeysWithValues: playlists.compactMap { p in p.id.map { ($0, p) } })
        func ids(_ id: Int64, _ rng: inout G) -> [Int64] {
            if let done = out[id] { return done }
            guard let p = byId[id], inProgress.insert(id).inserted else { return [] }   // cycle → empty
            defer { inProgress.remove(id) }
            var result: [Int64]
            if p.isFolder {
                var seen = Set<Int64>()
                result = []
                for c in playlists where c.parentId == id {
                    for t in ids(c.id!, &rng) where seen.insert(t).inserted { result.append(t) }
                }
            } else if let smart = p.smart, smart.liveUpdating {
                var inner = rng
                let ctx = SmartContext(now: now, calendar: calendar) { pid in Set(ids(pid, &inner)) }
                result = SmartEvaluator.evaluate(smart, tracks: tracks, context: ctx, using: &rng).compactMap(\.id)
            } else {
                result = manual[id] ?? []
            }
            out[id] = result
            return result
        }
        for p in playlists { if let id = p.id { _ = ids(id, &rng) } }
        return out
    }

    public static func resolve(playlists: [Playlist], manual: [Int64: [Int64]], tracks: [Track],
                               now: Date = Date(), calendar: Calendar = .current) -> [Int64: [Int64]] {
        var rng = SystemRandomNumberGenerator()
        return resolve(playlists: playlists, manual: manual, tracks: tracks, now: now, calendar: calendar, using: &rng)
    }
}
