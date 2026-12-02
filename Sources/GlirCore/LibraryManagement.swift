import Foundation
import GRDB

/// Whether the remembered custom library folder can be used right now.
public enum CustomRootStatus: Equatable {
    /// No custom folder is set (the default library is used).
    case notSet
    /// The folder exists.
    case available(String)
    /// The folder is missing; `volume` names the external volume that isn't mounted, if that is the cause.
    case unavailable(path: String, volume: String?)
}

extension LibraryPaths {
    /// Pure check of a remembered folder (nothing is created).
    public static func customRootStatus(path: String? = customRootPath, fileManager fm: FileManager = .default) -> CustomRootStatus {
        guard let path, !path.isEmpty else { return .notSet }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return .available(path) }
        var volume: String?
        let parts = path.split(separator: "/").map(String.init)
        if parts.count >= 2, parts[0] == "Volumes", !fm.fileExists(atPath: "/Volumes/" + parts[1]) { volume = parts[1] }
        return .unavailable(path: path, volume: volume)
    }
}

extension LibraryDatabase {
    /// Folds the write-ahead log into the main database file so the file alone is a complete copy.
    public func checkpoint() throws {
        try dbQueue.writeWithoutTransaction { try $0.checkpoint(.truncate) }
    }
}

/// Moving a whole library folder to another folder or volume: plan, copy, verify. The original is only
/// touched by the caller, after the user confirms; a failed or cancelled copy removes what it wrote.
public enum LibraryMove {
    public struct Entry: Equatable {
        public let relativePath: String
        public let isDirectory: Bool
        public let size: Int64
    }
    public struct Plan {
        public let source: URL
        public let destination: URL
        public let entries: [Entry]
        /// True when the destination folder doesn't exist yet (it is removed again if the copy fails).
        public let createsDestination: Bool
        public var totalBytes: Int64 { entries.reduce(0) { $0 + $1.size } }
        public var fileCount: Int { entries.filter { !$0.isDirectory }.count }
    }
    public enum MoveError: Error, Equatable, LocalizedError {
        case sourceMissing, sameFolder, destinationInsideSource, sourceInsideDestination, destinationNotEmpty
        case notEnoughSpace(needed: Int64, available: Int64)
        case verificationFailed(String)
        case cancelled
        public var errorDescription: String? {
            let f = ByteCountFormatter()
            switch self {
            case .sourceMissing: return "The current library folder couldn't be found."
            case .sameFolder: return "That is the folder the library is already in."
            case .destinationInsideSource: return "Choose a folder outside the current library folder."
            case .sourceInsideDestination: return "Choose a folder that doesn't contain the current library folder."
            case .destinationNotEmpty: return "Choose an empty folder. That one already has items in it."
            case .notEnoughSpace(let n, let a): return "There isn't enough free space there. The library needs \(f.string(fromByteCount: n)) and \(f.string(fromByteCount: a)) is available."
            case .verificationFailed(let p): return "The copy didn't match the original (\(p)). The original library was not changed."
            case .cancelled: return "The move was cancelled. The original library was not changed."
            }
        }
    }

    /// Room needed beyond the library's own size.
    public static let spaceMargin: Int64 = 50_000_000
    public static func hasRoom(needed: Int64, available: Int64) -> Bool { available >= needed + spaceMargin }

    /// Free bytes on the volume holding `url` (or its nearest existing parent).
    public static func availableBytes(at url: URL) -> Int64? {
        var u = url
        while !FileManager.default.fileExists(atPath: u.path), u.path != "/" { u.deleteLastPathComponent() }
        let v = try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let n = v?.volumeAvailableCapacityForImportantUsage { return n }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }

    public static func checkSpace(_ plan: Plan, available: Int64? = nil) throws {
        guard let avail = available ?? availableBytes(at: plan.destination) else { return }
        if !hasRoom(needed: plan.totalBytes, available: avail) { throw MoveError.notEnoughSpace(needed: plan.totalBytes, available: avail) }
    }

    /// The database file and its sidecars are copied last (after a checkpoint) so the copy is consistent.
    static func isDatabaseFile(_ rel: String) -> Bool { rel.hasPrefix("Glir Library.sqlite") }

    public static func plan(source: URL, destination: URL) throws -> Plan {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir), isDir.boolValue else { throw MoveError.sourceMissing }
        let s = source.resolvingSymlinksInPath().standardizedFileURL.path
        let d = destination.resolvingSymlinksInPath().standardizedFileURL.path
        if s == d { throw MoveError.sameFolder }
        if d.hasPrefix(s + "/") { throw MoveError.destinationInsideSource }
        if s.hasPrefix(d + "/") { throw MoveError.sourceInsideDestination }
        var created = true
        if fm.fileExists(atPath: destination.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw MoveError.destinationNotEmpty }
            created = false
            let items = (try? fm.contentsOfDirectory(atPath: destination.path)) ?? []
            if items.contains(where: { $0 != ".DS_Store" }) { throw MoveError.destinationNotEmpty }
        }
        var entries: [Entry] = []
        guard let e = fm.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey], options: []) else { throw MoveError.sourceMissing }
        let base = source.standardizedFileURL.path + "/"
        while let u = e.nextObject() as? URL {
            let rel = u.standardizedFileURL.path.replacingOccurrences(of: base, with: "")
            if rel.hasSuffix("-wal") || rel.hasSuffix("-shm") { continue }
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey])
            let dir = (v?.isDirectory ?? false) && !(v?.isSymbolicLink ?? false)
            entries.append(Entry(relativePath: rel, isDirectory: dir, size: Int64(v?.fileSize ?? 0)))
        }
        return Plan(source: source, destination: destination, entries: entries, createsDestination: created)
    }

    /// Copies the plan, then verifies it. On any failure or cancel the destination is cleaned and the error thrown.
    /// `beforeDatabaseCopy` runs just before the database file is copied (checkpoint it there).
    public static func copy(_ plan: Plan, shouldCancel: () -> Bool = { false },
                            beforeDatabaseCopy: () -> Void = {}, progress: (Int64) -> Void = { _ in }) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: plan.destination, withIntermediateDirectories: true)
            var done: Int64 = 0
            let ordered = plan.entries.filter { !isDatabaseFile($0.relativePath) } + plan.entries.filter { isDatabaseFile($0.relativePath) }
            var announced = false
            for e in ordered {
                if shouldCancel() { throw MoveError.cancelled }
                if !announced, isDatabaseFile(e.relativePath) { beforeDatabaseCopy(); announced = true }
                let from = plan.source.appendingPathComponent(e.relativePath), to = plan.destination.appendingPathComponent(e.relativePath)
                if e.isDirectory { try fm.createDirectory(at: to, withIntermediateDirectories: true) }
                else { try fm.copyItem(at: from, to: to) }
                done += e.size
                progress(done)
            }
            try verify(plan)
        } catch {
            cleanup(plan)
            throw error
        }
    }

    /// Every planned item is present at the destination with the same size.
    public static func verify(_ plan: Plan) throws {
        let fm = FileManager.default
        for e in plan.entries {
            let to = plan.destination.appendingPathComponent(e.relativePath)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: to.path, isDirectory: &isDir) || (try? fm.destinationOfSymbolicLink(atPath: to.path)) != nil else { throw MoveError.verificationFailed(e.relativePath) }
            if !e.isDirectory {
                let size = (try? to.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
                // The database may legitimately have changed size if it was written to after the plan was made.
                if size != e.size, !isDatabaseFile(e.relativePath) { throw MoveError.verificationFailed(e.relativePath) }
            }
        }
    }

    /// Removes what a failed copy wrote (the destination was empty or absent beforehand).
    public static func cleanup(_ plan: Plan) {
        let fm = FileManager.default
        if plan.createsDestination { try? fm.removeItem(at: plan.destination); return }
        for n in (try? fm.contentsOfDirectory(atPath: plan.destination.path)) ?? [] {
            try? fm.removeItem(at: plan.destination.appendingPathComponent(n))
        }
    }
}
