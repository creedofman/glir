import Foundation

/// Devices waiting to sync, one at a time, with combined progress.
public struct SyncQueue: Equatable {
    public private(set) var pending: [String] = []
    public private(set) var current: String?
    public private(set) var finished: [String] = []
    public private(set) var failures: [String: String] = [:]
    /// Devices queued since the queue was last idle (for "2 of 3").
    public private(set) var batchTotal = 0
    public init() {}

    public var isIdle: Bool { current == nil && pending.isEmpty }
    public var batchDone: Int { finished.count }
    public func isQueued(_ id: String) -> Bool { pending.contains(id) || current == id }

    /// Adds devices that aren't already waiting or running; returns how many were new.
    @discardableResult
    public mutating func enqueue(_ ids: [String]) -> Int {
        if isIdle { finished = []; failures = [:]; batchTotal = 0 }
        var added = 0
        for id in ids where !isQueued(id) {
            pending.append(id); added += 1; batchTotal += 1
            finished.removeAll { $0 == id }
        }
        return added
    }

    /// Starts the next device unless one is running.
    public mutating func startNext() -> String? {
        guard current == nil, !pending.isEmpty else { return nil }
        current = pending.removeFirst()
        return current
    }

    public mutating func finishCurrent(error: String? = nil) {
        guard let c = current else { return }
        finished.append(c)
        if let error { failures[c] = error }
        current = nil
    }

    /// Drops a device that went away (ejected) from the waiting list.
    public mutating func remove(_ id: String) { pending.removeAll { $0 == id } }

    /// 0...1 over the whole batch, given the running device's own progress.
    public func fraction(currentFraction: Double) -> Double {
        guard batchTotal > 0 else { return 0 }
        let cur = current == nil ? 0 : min(1, max(0, currentFraction))
        return min(1, (Double(finished.count) + cur) / Double(batchTotal))
    }

    /// "Device 2 of 3".
    public var position: (index: Int, of: Int)? {
        current == nil ? nil : (finished.count + 1, batchTotal)
    }
}
