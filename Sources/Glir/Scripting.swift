import AppKit
import GlirCore

// AppleScript support (see Resources/Glir.sdef). All of this runs on the main thread.

@MainActor private var scriptDelegate: AppDelegate? { NSApp.delegate as? AppDelegate }

private func onMain<T>(_ body: @MainActor () -> T) -> T {
    if Thread.isMainThread { return MainActor.assumeIsolated(body) }
    return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}

/// A song as AppleScript sees it. Looked up by id on every read, so edits show up immediately.
@objc(GlirScriptTrack)
final class GlirScriptTrack: NSObject {
    let trackId: Int64
    init(_ id: Int64) { trackId = id }
    private var track: Track? { onMain { scriptDelegate?.store.tracksById[trackId] } }

    override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let desc = NSClassDescription(for: NSApplication.self) as? NSScriptClassDescription else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: desc, containerSpecifier: nil, key: "scriptTracks", uniqueID: NSNumber(value: trackId))
    }
    @objc func handlePlayCommand(_ c: NSScriptCommand) -> Any? {
        onMain { scriptDelegate?.player.play(queue: [trackId], startAt: 0) }
        return nil
    }
    @objc var scriptID: Int { Int(trackId) }
    @objc var scriptName: String { track?.title ?? "" }
    @objc var scriptArtist: String { track?.artist ?? "" }
    @objc var scriptAlbum: String { track?.album ?? "" }
    @objc var scriptGenre: String { track?.genre ?? "" }
    @objc var scriptYear: Int { track?.year ?? 0 }
    @objc var scriptDuration: Double { track?.duration ?? 0 }
    @objc var scriptPlayCount: Int { track?.playCount ?? 0 }
    @objc var scriptRating: Int {
        get { track?.rating ?? 0 }
        set {
            let r = max(0, min(100, newValue))
            onMain {
                guard let d = scriptDelegate, let t = d.store.tracksById[trackId] else { return }
                var e = TrackEdit(); e.rating = r
                d.store.applyEdit(e, to: [t])
            }
        }
    }
}

@objc(GlirScriptPlaylist)
final class GlirScriptPlaylist: NSObject {
    let playlistId: Int64
    init(_ id: Int64) { playlistId = id }
    override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let desc = NSClassDescription(for: NSApplication.self) as? NSScriptClassDescription else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: desc, containerSpecifier: nil, key: "scriptPlaylists", uniqueID: NSNumber(value: playlistId))
    }
    @objc func handlePlayCommand(_ c: NSScriptCommand) -> Any? {
        let ids = self.ids
        if ids.isEmpty { c.scriptErrorNumber = -1728; c.scriptErrorString = "The playlist is empty."; return nil }
        onMain { scriptDelegate?.player.play(queue: ids, startAt: 0) }
        return nil
    }
    @objc var scriptID: Int { Int(playlistId) }
    @objc var scriptName: String { onMain { scriptDelegate?.store.playlist(playlistId)?.name ?? "" } }
    @objc var scriptTracks: [GlirScriptTrack] {
        onMain { (scriptDelegate?.store.tracks(inPlaylist: playlistId) ?? []).compactMap(\.id).map(GlirScriptTrack.init) }
    }
    var ids: [Int64] { onMain { (scriptDelegate?.store.tracks(inPlaylist: playlistId) ?? []).compactMap(\.id) } }
}

extension NSApplication {
    @objc var scriptName: String { "Glir" }
    @objc var scriptVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// 'GlSt' stopped, 'GlPl' playing, 'GlPa' paused.
    @objc var scriptPlayerState: UInt32 {
        onMain {
            guard let p = scriptDelegate?.player, p.currentTrackId != nil else { return ScriptCodes.stopped }
            return p.isPlaying ? ScriptCodes.playing : ScriptCodes.paused
        }
    }
    @objc var scriptPlayerPosition: Double {
        get { onMain { scriptDelegate?.player.currentTime ?? 0 } }
        set { onMain { scriptDelegate?.player.seek(toSeconds: newValue) } }
    }
    @objc var scriptSoundVolume: Int {
        get { onMain { Int(((scriptDelegate?.player.volume ?? 0) * 100).rounded()) } }
        set { onMain { scriptDelegate?.player.volume = Float(max(0, min(100, newValue))) / 100 } }
    }
    @objc var scriptShuffling: Bool {
        get { onMain { scriptDelegate?.player.shuffle ?? false } }
        set { onMain { scriptDelegate?.player.shuffle = newValue } }
    }
    @objc var scriptCurrentTrack: GlirScriptTrack? {
        onMain { scriptDelegate?.player.currentTrackId.map(GlirScriptTrack.init) }
    }
    @objc var scriptTracks: [GlirScriptTrack] {
        onMain { (scriptDelegate?.store.tracks ?? []).compactMap(\.id).map(GlirScriptTrack.init) }
    }
    @objc var scriptPlaylists: [GlirScriptPlaylist] {
        onMain { (scriptDelegate?.store.playlists ?? []).filter { !$0.isFolder }.compactMap(\.id).map(GlirScriptPlaylist.init) }
    }
    @objc(valueInScriptTracksWithUniqueID:) func valueInScriptTracks(uniqueID: Any) -> GlirScriptTrack? {
        guard let n = (uniqueID as? NSNumber)?.int64Value, onMain({ scriptDelegate?.store.tracksById[n] != nil }) else { return nil }
        return GlirScriptTrack(n)
    }
    @objc(valueInScriptTracksWithName:) func valueInScriptTracks(name: String) -> GlirScriptTrack? {
        onMain { scriptDelegate?.store.tracks.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }?.id.map(GlirScriptTrack.init) }
    }
    @objc(valueInScriptPlaylistsWithUniqueID:) func valueInScriptPlaylists(uniqueID: Any) -> GlirScriptPlaylist? {
        guard let n = (uniqueID as? NSNumber)?.int64Value, onMain({ scriptDelegate?.store.playlist(n) != nil }) else { return nil }
        return GlirScriptPlaylist(n)
    }
    @objc(valueInScriptPlaylistsWithName:) func valueInScriptPlaylists(name: String) -> GlirScriptPlaylist? {
        onMain { scriptDelegate?.store.playlists.first { !$0.isFolder && $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id.map(GlirScriptPlaylist.init) }
    }
}

enum ScriptCodes {
    static let stopped = fourCC("GlSt"), playing = fourCC("GlPl"), paused = fourCC("GlPa")
    static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
}

/// play / pause / playpause / stop / next track / previous track / search — one class for all of them.
@objc(GlirScriptCommand)
final class GlirScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        var result: Any?
        onMain { result = run() }
        return result
    }

    @MainActor private func run() -> Any? {
        guard let d = scriptDelegate else { return nil }
        do {
            if LibraryPaths.isTestMode { log("script command: \(commandDescription.commandName) args=\(evaluatedArguments ?? [:])") }
            let p = d.player!
            switch commandDescription.commandName {
            case "play":
                if let target = directParameter {
                    var ids: [Int64] = []
                    for o in Self.objects(from: target) {
                        if let t = o as? GlirScriptTrack { ids.append(t.trackId) }
                        else if let pl = o as? GlirScriptPlaylist { ids.append(contentsOf: pl.ids) }
                    }
                    if ids.isEmpty { scriptErrorNumber = -1728; scriptErrorString = "Nothing to play."; return nil }
                    p.play(queue: ids, startAt: 0)
                } else if !p.isPlaying { p.togglePlayPause() }
            case "pause": if p.isPlaying { p.togglePlayPause() }
            case "playpause": p.togglePlayPause()
            case "stop": p.stop()
            case "next track": p.next()
            case "previous track": p.previous()
            case "search tracks":
                let q = (evaluatedArguments?["SearchText"] as? String) ?? ""
                // object specifiers, so a script can ask for name/artist/... of each match
                return TrackSearch.filter(d.store.tracks, query: q).compactMap(\.id).compactMap { GlirScriptTrack($0).objectSpecifier }
            default: break
            }
            return nil
        }
    }

    private static func objects(from target: Any) -> [Any] {
        if let spec = target as? NSScriptObjectSpecifier {
            let v = spec.objectsByEvaluatingSpecifier
            if let a = v as? [Any] { return a }
            return v.map { [$0] } ?? []
        }
        if let a = target as? [Any] { return a.flatMap { objects(from: $0) } }
        return [target]
    }
}
