import AppKit
import GlirCore

extension AppDelegate {
    /// M5 tour: GLIR_IMPORT=<tones/albums> GLIR_DEMO_M5=1 GLIR_DEMO_DIR=<out> GLIR_LIBRARY_ROOT=/tmp/x
    /// Print to PDF (all three styles), disc staging (audio CD / MP3 CD, nothing is burned), Create Version.
    func m5Tour(_ base: URL) {
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                let tracks = self.store.tracks.sorted { ($0.album, $0.trackNumber ?? 0) < ($1.album, $1.trackNumber ?? 0) }
                guard let firstAlbum = tracks.first?.album else { log("M5: empty library"); return }
                let one = tracks.filter { $0.album == firstAlbum }
                let pc = self.mainWindow.printController
                log("M5 print jewel: \(pc.savePDF(style: .jewelCase, tracks: one, listName: firstAlbum, to: base.appendingPathComponent("print-jewel.pdf")))")
                log("M5 print mix: \(pc.savePDF(style: .jewelCase, tracks: tracks, listName: "Road Trip Mix", to: base.appendingPathComponent("print-mix.pdf")))")
                log("M5 print songs: \(pc.savePDF(style: .songList, tracks: tracks, listName: "Library", to: base.appendingPathComponent("print-songs.pdf")))")
                log("M5 print albums: \(pc.savePDF(style: .albumList, tracks: tracks, listName: "Library", to: base.appendingPathComponent("print-albums.pdf")))")

                // disc staging (dry run)
                DispatchQueue.global().async {
                    var o = DiscOptions(); o.soundCheck = true
                    let list = Array(tracks.prefix(6))
                    for kind in [DiscKind.audioCD, .mp3CD] {
                        o.kind = kind
                        do {
                            let r = try DiscStager.stage(list, options: o, mediaRoot: LibraryPaths.media,
                                                         into: base.appendingPathComponent("burn-\(kind.rawValue)"), title: "Tour Mix", artist: "Various")
                            let size = r.image.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int } ?? 0
                            log("M5 burn dry-run \(kind.rawValue): \(r.files.count) files, image \(r.image?.lastPathComponent ?? "-") \(size) bytes")
                        } catch { log("M5 burn dry-run \(kind.rawValue) failed: \(error)") }
                    }
                    DispatchQueue.main.async {
                        // Create Version
                        let src = Array(tracks.prefix(2))
                        var done: NSObjectProtocol?
                        done = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
                            MainActor.assumeIsolated {
                                if let done { NotificationCenter.default.removeObserver(done) }
                                let m4a = self.store.tracks.filter { $0.fileExtension == "m4a" }
                                log("M5 versions: \(m4a.count) m4a; \(m4a.map { "\($0.relativePath) \($0.bitrate)kbps art=\($0.hasArtwork) rating=\($0.rating)" })")
                                self.mainWindow.trackList.table.selectRowIndexes(IndexSet(0..<min(4, self.mainWindow.trackList.displayed.count)), byExtendingSelection: false)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated {
                                    self.snapshot(self.mainWindow.window!, to: base.appendingPathComponent("library-with-m4a.png"))
                                    log("demo done")
                                } }
                            }
                        }
                        self.store.createVersions(of: src, setting: .aac256, replace: false)
                    }
                }
            }
        }
    }
}
