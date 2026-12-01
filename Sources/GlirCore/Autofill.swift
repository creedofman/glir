import Foundation

public enum AutofillSource: String, Codable, CaseIterable {
    case random, highestRated, leastPlayed, recentlyAdded
    public var title: String {
        switch self {
        case .random: return "Random songs"
        case .highestRated: return "Highest rated songs"
        case .leastPlayed: return "Least played songs"
        case .recentlyAdded: return "Most recently added songs"
        }
    }
}

public struct AutofillSettings: Codable, Equatable {
    public var source: AutofillSource = .random
    /// Space left free on the device (MB).
    public var reserveMB = 500
    /// Also fill on every automatic sync (otherwise only the Autofill button fills).
    public var onAutoSync = false
    public init() {}
    public var reserveBytes: Int64 { Int64(max(0, reserveMB)) * 1_000_000 }

    enum CodingKeys: String, CodingKey { case source, reserveMB, onAutoSync }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(AutofillSource.self, forKey: .source) ?? .random
        reserveMB = try c.decodeIfPresent(Int.self, forKey: .reserveMB) ?? 500
        onAutoSync = try c.decodeIfPresent(Bool.self, forKey: .onAutoSync) ?? false
    }
}

public enum AutofillMode {
    /// Keep songs an earlier fill put there (as far as they still fit); add nothing.
    case keep
    /// Keep them and add more until the space is used.
    case topUp
    /// Throw the old fill away and choose again.
    case replace
}

public enum Autofiller {
    /// Deterministic generator so a fill can be reproduced (and tested) from a seed.
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// Candidates in the order the source prefers.
    static func ordered(_ tracks: [Track], source: AutofillSource, seed: UInt64) -> [Track] {
        switch source {
        case .random:
            var g = SplitMix(state: seed)
            return tracks.sorted { ($0.id ?? 0) < ($1.id ?? 0) }.shuffled(using: &g)
        case .highestRated:
            return tracks.sorted { ($0.rating, $1.playCount, $1.id ?? 0) > ($1.rating, $0.playCount, $0.id ?? 0) }
        case .leastPlayed:
            return tracks.sorted { a, b in
                if a.playCount != b.playCount { return a.playCount < b.playCount }
                return (a.lastPlayed ?? .distantPast) < (b.lastPlayed ?? .distantPast)
            }
        case .recentlyAdded:
            return tracks.sorted { $0.dateAdded > $1.dateAdded }
        }
    }

    /// Space the fill may use: free space plus what the earlier fill (and any other song that leaves) occupies,
    /// minus what the normal selection needs and the reserve.
    public static func budget(freeBytes: Int64, bytesFreedByPlan: Int64, bytesNeededByPlan: Int64, reserveBytes: Int64) -> Int64 {
        freeBytes + bytesFreedByPlan - bytesNeededByPlan - reserveBytes
    }

    /// Chooses the songs to autofill.
    /// - Parameters:
    ///   - library: all tracks; only enabled music the profile can play (or that will be converted) qualifies.
    ///   - base: songs already chosen by the normal selection (never repeated).
    ///   - existing: ids an earlier fill put on the device.
    ///   - sizeOf: what a song occupies on the device (converted size where it applies).
    ///   - budget: bytes available to the fill in total (see `budget`).
    public static func choose(library: [Track], base: [Track], existing: Set<Int64>, mode: AutofillMode,
                              source: AutofillSource, budget: Int64, sizeOf: (Track) -> Int64,
                              playable: (Track) -> Bool = { _ in true }, seed: UInt64 = 1) -> [Track] {
        let baseIds = Set(base.compactMap(\.id))
        let pool = library.filter { t in
            guard let id = t.id, t.mediaKind == MediaKind.music, t.enabled, !baseIds.contains(id), playable(t) else { return false }
            return true
        }
        var left = budget
        var out: [Track] = []
        var used = Set<Int64>()
        if mode != .replace {
            // earlier fill stays, in a stable order, as far as it fits
            for t in pool.filter({ existing.contains($0.id!) }).sorted(by: { $0.id! < $1.id! }) {
                let n = sizeOf(t)
                if n <= left { out.append(t); used.insert(t.id!); left -= n }
            }
        }
        guard mode != .keep else { return out }
        for t in ordered(pool.filter { !used.contains($0.id!) }, source: source, seed: seed) {
            let n = sizeOf(t)
            if n <= left { out.append(t); left -= n }
        }
        return out
    }
}
