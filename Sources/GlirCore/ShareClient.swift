import Foundation

public enum ShareClientError: Error, LocalizedError {
    case unauthorized, http(Int), badResponse, notFound
    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "The password was not accepted."
        case .http(let s): return "The shared library answered with status \(s)."
        case .badResponse: return "The shared library sent something Glir doesn't understand."
        case .notFound: return "The song is no longer shared."
        }
    }
}

/// Talks to another Glir's sharing server.
public final class ShareClient: @unchecked Sendable {
    public let base: URL
    public var password: String
    private let session: URLSession

    public init(base: URL, password: String = "") {
        self.base = base; self.password = password
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg)
    }

    private func request(_ path: String) -> URLRequest {
        var r = URLRequest(url: URL(string: path, relativeTo: base)!.absoluteURL)
        if !password.isEmpty { r.setValue(ShareAuth.basicHeader(password: password), forHTTPHeaderField: "Authorization") }
        return r
    }

    private func check(_ resp: URLResponse) throws {
        guard let h = resp as? HTTPURLResponse else { throw ShareClientError.badResponse }
        switch h.statusCode {
        case 200, 206: return
        case 401: throw ShareClientError.unauthorized
        case 404: throw ShareClientError.notFound
        default: throw ShareClientError.http(h.statusCode)
        }
    }

    public func info() async throws -> ShareInfo {
        let (d, r) = try await session.data(for: request("/api/info"))
        try check(r)
        guard let i = try? JSONDecoder().decode(ShareInfo.self, from: d) else { throw ShareClientError.badResponse }
        return i
    }

    public func library() async throws -> ShareLibraryPayload {
        let (d, r) = try await session.data(for: request("/api/library"))
        try check(r)
        guard let l = try? JSONDecoder().decode(ShareLibraryPayload.self, from: d) else { throw ShareClientError.badResponse }
        return l
    }

    public func artwork(trackId: Int64, maxPixels: Int) async throws -> Data {
        let (d, r) = try await session.data(for: request("/api/tracks/\(trackId)/art?size=\(maxPixels)"))
        try check(r)
        return d
    }

    /// Synchronous variant for background queues (album cover loading).
    public func artworkSync(trackId: Int64, maxPixels: Int) -> Data? {
        var out: Data?
        let sem = DispatchSemaphore(value: 0)
        session.dataTask(with: request("/api/tracks/\(trackId)/art?size=\(maxPixels)")) { d, r, _ in
            if let r, (try? self.check(r)) != nil { out = d }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    /// Downloads the original file to `dest` (written atomically).
    public func download(trackId: Int64, to dest: URL) async throws {
        let (tmp, r) = try await session.download(for: request("/api/tracks/\(trackId)/audio"))
        try check(r)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    /// A range of the original file (used by tests and progressive playback).
    public func range(trackId: Int64, _ from: Int64, _ to: Int64) async throws -> Data {
        var req = request("/api/tracks/\(trackId)/audio")
        req.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        let (d, r) = try await session.data(for: req)
        try check(r)
        return d
    }
}
