import Foundation

/// Locates and runs command-line tools (ffmpeg/ffprobe from Homebrew).
/// Apps launched from Finder get a minimal PATH, so we search known locations explicitly.
public enum ExternalTools {
    static let searchDirs = ["/usr/local/bin", "/opt/homebrew/bin",
                             NSHomeDirectory() + "/.homebrew/bin", "/usr/bin"]
    /// Extra places to look first (tests point this at the repo's vendor/ folder).
    public static var extraDirs: [String] = []

    /// Directories searched, in order: extraDirs (tests), the app bundle's Resources, then system locations.
    public static func searchOrder(bundleDir: String? = Bundle.main.resourcePath) -> [String] {
        extraDirs + (bundleDir.map { [$0] } ?? []) + searchDirs
    }

    /// Tools bundled inside Glir.app (Contents/Resources) win over system ones.
    public static func find(_ name: String, bundleDir: String? = Bundle.main.resourcePath) -> URL? {
        for d in searchOrder(bundleDir: bundleDir) {
            let p = d + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    public static var ffmpeg: URL? { find("ffmpeg") }
    public static var ffprobe: URL? { find("ffprobe") }

    public struct Result {
        public var status: Int32
        public var stdout: Data
        public var stderr: String
    }

    public enum ToolError: Error, LocalizedError {
        case missing(String)
        case failed(String, String)
        public var errorDescription: String? {
            switch self {
            case .missing(let t): return "\(t) was not found. Reinstall Glir, or run: brew install ffmpeg"
            case .failed(let t, let err): return "\(t) failed: \(err)"
            }
        }
    }

    /// Runs a tool synchronously. Call from a background thread.
    @discardableResult
    public static func run(_ tool: URL, _ args: [String]) throws -> Result {
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, stdout: outData,
                      stderr: String(decoding: errData, as: UTF8.self))
    }
}
