import Foundation

/// The explicit "Up Next" list (consumed before the main queue).
public struct UpNextList: Equatable, Sendable {
    public private(set) var ids: [Int64] = []
    public init(_ ids: [Int64] = []) { self.ids = ids }

    public mutating func playNext(_ new: [Int64]) { ids.insert(contentsOf: new, at: 0) }
    public mutating func append(_ new: [Int64]) { ids.append(contentsOf: new) }
    public mutating func clear() { ids = [] }
    public mutating func remove(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) where ids.indices.contains(i) { ids.remove(at: i) }
    }
    public mutating func removeFirst() -> Int64? { ids.isEmpty ? nil : ids.removeFirst() }
    public mutating func removeAll(where pred: (Int64) -> Bool) { ids.removeAll(where: pred) }

    /// Moves rows the way NSTableView drag-reordering describes it: `to` is the drop row in the original order.
    public mutating func move(from offsets: IndexSet, to: Int) {
        let moving = offsets.sorted().filter { ids.indices.contains($0) }.map { ids[$0] }
        let before = offsets.filter { $0 < to }.count
        for i in offsets.sorted(by: >) where ids.indices.contains(i) { ids.remove(at: i) }
        let at = max(0, min(ids.count, to - before))
        ids.insert(contentsOf: moving, at: at)
    }
}

/// Last N songs played, for Previous.
public struct PlayHistory: Equatable, Sendable {
    public private(set) var ids: [Int64] = []
    public let limit: Int
    public init(limit: Int = 100) { self.limit = limit }
    public mutating func push(_ id: Int64) {
        ids.append(id)
        if ids.count > limit { ids.removeFirst(ids.count - limit) }
    }
    public mutating func pop() -> Int64? { ids.popLast() }
}

public enum PlaybackRules {
    /// A skip: the listener moved on before 20 seconds had played. Audiobooks never count.
    public static func isSkip(elapsed: Double, isAudiobook: Bool, skipWindow: Double = 20) -> Bool {
        !isAudiobook && elapsed >= 0 && elapsed < skipWindow
    }

    /// Frames of overlap between two consecutive songs (0 = none). Never across a gapless album
    /// transition, never for audiobooks, and never longer than half of either song.
    public static func crossfadeFrames(seconds: Int, sampleRate: Double, current: Track, next: Track,
                                       currentGapless: Bool, nextGapless: Bool,
                                       currentFrames: Int64, nextFrames: Int64) -> Int64 {
        guard seconds > 0, !current.isAudiobook, !next.isAudiobook else { return 0 }
        if currentGapless, nextGapless, albumKey(current) == albumKey(next), !current.album.isEmpty { return 0 }
        let want = Int64(Double(min(seconds, 12)) * sampleRate)
        return max(0, min(want, currentFrames / 2, nextFrames / 2))
    }
}
