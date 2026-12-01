import Foundation
import GRDB

/// Library backups: a zip of the database, settings and device settings (never the media files).
public enum LibraryBackup {
    public enum BackupError: LocalizedError {
        case zipFailed(String), notABackup
        public var errorDescription: String? {
            switch self {
            case .zipFailed(let s): return "The archive tool failed: \(s)"
            case .notABackup: return "That file isn't a Glir library backup."
            }
        }
    }
    public static let databaseName = "Glir Library.sqlite"
    public static let settingsName = "settings.plist"
    public static let devicesName = "Devices"

    static func run(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            throw BackupError.zipFailed(String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
        }
    }

    /// Writes `destination` (a .zip). The database is copied with SQLite's backup API, so it's consistent while in use.
    public static func create(db: LibraryDatabase, devicesFolder: URL, settings: [String: Any], to destination: URL) throws {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("glir-backup-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        let copy = try DatabaseQueue(path: stage.appendingPathComponent(databaseName).path)
        try db.dbQueue.backup(to: copy)
        try copy.close()
        let data = try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
        try data.write(to: stage.appendingPathComponent(settingsName))
        if fm.fileExists(atPath: devicesFolder.path) { try fm.copyItem(at: devicesFolder, to: stage.appendingPathComponent(devicesName)) }
        try? fm.removeItem(at: destination)
        try run(["-c", "-k", stage.path, destination.path])
    }

    /// Replaces the library's contents (in place, in the open database) with the backup's, and restores device settings.
    /// Returns the saved settings so the app can reapply them.
    @discardableResult
    public static func restore(from zip: URL, into db: LibraryDatabase, devicesFolder: URL) throws -> [String: Any] {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("glir-restore-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        do { try run(["-x", "-k", zip.path, stage.path]) } catch { throw BackupError.notABackup }
        let dbURL = stage.appendingPathComponent(databaseName)
        guard fm.fileExists(atPath: dbURL.path) else { throw BackupError.notABackup }
        let source = try DatabaseQueue(path: dbURL.path)
        try source.backup(to: db.dbQueue)
        try source.close()
        try LibraryDatabase.migrator.migrate(db.dbQueue)   // a backup from an older version gets brought up to date
        let dev = stage.appendingPathComponent(devicesName)
        if fm.fileExists(atPath: dev.path) {
            try fm.createDirectory(at: devicesFolder, withIntermediateDirectories: true)
            for f in (try? fm.contentsOfDirectory(atPath: dev.path)) ?? [] {
                let to = devicesFolder.appendingPathComponent(f)
                try? fm.removeItem(at: to)
                try fm.copyItem(at: dev.appendingPathComponent(f), to: to)
            }
        }
        if let d = try? Data(contentsOf: stage.appendingPathComponent(settingsName)),
           let s = (try? PropertyListSerialization.propertyList(from: d, options: [], format: nil)) as? [String: Any] { return s }
        return [:]
    }
}
