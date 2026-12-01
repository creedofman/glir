import Foundation
import AVFoundation

public enum PodcastDownloadError: Error, LocalizedError {
    case noEpisode, badURL, http(Int)
    public var errorDescription: String? {
        switch self {
        case .noEpisode: return "That episode no longer exists."
        case .badURL: return "The episode has no download address."
        case .http(let c): return "The server answered with an error (\(c))."
        }
    }
}

/// Downloads an episode into `Media/Podcasts/<Show>/` and adds it to the library as a "podcast" track.
public final class PodcastDownloader: @unchecked Sendable {
    let db: LibraryDatabase
    let mediaRoot: URL
    /// Fetches a file to a temporary location (injectable for tests).
    public typealias Fetch = @Sendable (URL) async throws -> URL
    let fetch: Fetch

    public init(db: LibraryDatabase, mediaRoot: URL, fetch: Fetch? = nil) {
        self.db = db
        self.mediaRoot = mediaRoot
        self.fetch = fetch ?? { url in
            var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            r.setValue("Glir/1.0 (podcast reader)", forHTTPHeaderField: "User-Agent")
            let (tmp, resp) = try await URLSession.shared.download(for: r)
            if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw PodcastDownloadError.http(h.statusCode) }
            return tmp
        }
    }

    @discardableResult
    public func download(episodeId: Int64) async throws -> Track {
        guard let ep = try db.episode(id: episodeId), let show = try db.podcast(id: ep.podcastId) else { throw PodcastDownloadError.noEpisode }
        let fm = FileManager.default
        if let tid = ep.trackId, let t = try db.track(id: tid), fm.fileExists(atPath: mediaRoot.appendingPathComponent(t.relativePath).path) { return t }
        guard let url = URL(string: ep.enclosureURL), url.scheme != nil else { throw PodcastDownloadError.badURL }
        let tmp = try await fetch(url)
        defer { try? fm.removeItem(at: tmp) }

        let rel = FileNaming.unique(PodcastFiles.relativePath(show: show.displayTitle, episode: ep)) { candidate in
            fm.fileExists(atPath: self.mediaRoot.appendingPathComponent(candidate).path) || ((try? self.db.pathExists(candidate)) ?? false)
        }
        let dest = mediaRoot.appendingPathComponent(rel)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: tmp, to: dest)

        var t = Track(relativePath: rel)
        t.title = ep.title.isEmpty ? "Episode" : ep.title
        t.artist = show.author.isEmpty ? show.displayTitle : show.author
        t.album = show.displayTitle
        t.genre = "Podcast"
        t.comment = ep.summary.prefix(500).description
        if let d = ep.pubDate { t.year = Calendar(identifier: .gregorian).component(.year, from: d) }
        t.mediaKind = MediaKind.podcast
        t.fileSize = (try fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
        t.duration = ep.duration
        if let d = try? await AVURLAsset(url: dest).load(.duration), d.isNumeric, d.seconds > 0 { t.duration = d.seconds }
        if t.duration > 0 { t.bitrate = Int(Double(t.fileSize) * 8 / t.duration / 1000) }
        t.dateAdded = Date(); t.dateModified = Date()
        t = try db.insert(t)
        try db.linkEpisode(id: episodeId, trackId: t.id!, path: rel)
        return t
    }
}
