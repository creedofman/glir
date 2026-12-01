import Foundation

/// iTunes "View Options" for one source: which columns, in what order, how sorted, and how grouped.
public struct ViewOptions: Codable, Equatable {
    public enum Grouping: String, Codable, CaseIterable {
        case none, album, artist, genre, year
        public var label: String {
            switch self {
            case .none: return "None"
            case .album: return "Album"
            case .artist: return "Artist"
            case .genre: return "Genre"
            case .year: return "Year"
            }
        }
    }
    public struct Sort: Codable, Equatable {
        public var key: String
        public var ascending: Bool
        public init(key: String, ascending: Bool) { self.key = key; self.ascending = ascending }
    }
    /// Ordered ids of the visible columns; nil = the defaults.
    public var columns: [String]?
    public var sort: [Sort]?
    public var grouping: Grouping = .none
    public init(columns: [String]? = nil, sort: [Sort]? = nil, grouping: Grouping = .none) {
        self.columns = columns; self.sort = sort; self.grouping = grouping
    }
}

/// Persists `ViewOptions` per source ("library", "audiobooks", "playlist:<id>").
public final class ViewOptionsStore {
    private let defaults: UserDefaults
    private let key: String
    private var all: [String: ViewOptions]

    public init(defaults: UserDefaults = .standard, key: String = "viewOptions") {
        self.defaults = defaults; self.key = key
        all = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: ViewOptions].self, from: $0) } ?? [:]
    }

    public static func sourceKey(playlist id: Int64) -> String { "playlist:\(id)" }

    public func options(for source: String) -> ViewOptions { all[source] ?? ViewOptions() }

    public func set(_ o: ViewOptions, for source: String) {
        if o == ViewOptions() { all[source] = nil } else { all[source] = o }
        if let d = try? JSONEncoder().encode(all) { defaults.set(d, forKey: key) }
    }

    public func remove(source: String) { all[source] = nil; if let d = try? JSONEncoder().encode(all) { defaults.set(d, forKey: key) } }
}
