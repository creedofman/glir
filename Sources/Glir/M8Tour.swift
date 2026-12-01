import AppKit
import GlirCore

extension AppDelegate {
    /// M8 tour (throwaway library only):
    ///   GLIR_LIBRARY_ROOT=/tmp/x GLIR_DEMO_M8=1 GLIR_IMPORT=<mp3 (and m4b) dir> GLIR_DEMO_DEVICE=/Volumes/A[,/Volumes/B] GLIR_DEMO_DIR=<out>
    func m8Tour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        func step(_ s: String) { log("M8 TOUR: " + s) }
        let w = mainWindow!
        let vols = (ProcessInfo.processInfo.environment["GLIR_DEMO_DEVICE"] ?? "").split(separator: ",")
            .map { URL(fileURLWithPath: String($0), isDirectory: true) }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                step("imported \(self.store.tracks.count) tracks; secrets store = \(type(of: Secrets.store))")
                Prefs.acoustIDKey = "demo-key"
                step("acoustID round-trip = \(Prefs.acoustIDKey)")
                // ratings so Autofill has something to rank
                for (i, var t) in self.store.tracks.enumerated() where t.mediaKind == "music" {
                    t.rating = [0, 60, 80, 100, 40][i % 5]; t.playCount = i % 4
                    try? self.store.db.update(t)
                }
                self.store.reloadTracks()
                later(1) { setup() }
            }
        }

        func setup() {
            devices.rescan()
            guard let first = vols.first else { step("no GLIR_DEMO_DEVICE"); return }
            for (i, v) in vols.enumerated() {
                do { try devices.setUp(v, name: i == 0 ? "Rockbox Test" : "Second Card", profile: i == 0 ? .rockbox : .genericUSB) }
                catch { step("setup failed \(error)") }
            }
            let album = self.store.tracks.first { $0.mediaKind == "music" && !$0.album.isEmpty }.map(DeviceSettings.albumKey)
            for v in vols {
                devices.updateSettings(v) { s in
                    s.scope = .selected; s.albums = album.map { [$0] } ?? []; s.audiobookScope = .nothing
                    s.convertKbps = 128
                    s.autofill.source = .highestRated; s.autofill.reserveMB = 20; s.autofill.onAutoSync = true
                    s.syncPlayCountsBack = true
                    s.profileName = v == first ? "My Rockbox" : nil
                }
            }
            w.sourceList.select(.device(first))
            later(1.5) {
                shot("m8-1-device-top.png")
                self.devices.rescan()
                // a scrobbler log as Rockbox would write it, for the first library song
                if let t = self.store.tracks.first(where: { $0.mediaKind == "music" }) {
                    let log = "#AUDIOSCROBBLER/1.1\n#TZ/UNKNOWN\n#CLIENT/Rockbox demo\n" +
                        (0..<3).map { _ in "\(t.artist)\t\(t.album)\t\(t.title)\t\(t.trackNumber ?? 1)\t200\tL\t1700000000\t\n" }.joined()
                    try? Data(log.utf8).write(to: first.appendingPathComponent(".scrobbler.log"))
                    step("before: playCount(\(t.title)) = \(t.playCount)")
                }
                var fin: NSObjectProtocol?
                var finished = 0
                fin = NotificationCenter.default.addObserver(forName: .syncFinished, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        finished += 1
                        step("syncFinished \(finished)/\(vols.count) error=\(self.devices.lastError ?? "none")")
                        guard finished >= vols.count else { return }
                        if let fin { NotificationCenter.default.removeObserver(fin) }
                        report()
                    }
                }
                step("Sync All Devices")
                self.devices.syncAll()
                later(1.2) { step("queue: current=\(self.devices.queue.current ?? "-") pending=\(self.devices.queue.pending.count) total=\(self.devices.queue.batchTotal)"); shot("m8-2-syncing-queue.png") }
            }
        }

        func report() {
            for v in vols {
                let m = SyncManifest.read(volume: v)
                let conv = m.tracks.values.filter { $0.variant != nil }.count
                step("\(v.lastPathComponent): \(m.tracks.count) songs, \(conv) converted, \(m.autofilledIds.count) autofilled (\(m.autofilledBytes) bytes), playlists=\(m.playlists)")
                let fm = FileManager.default
                step("\(v.lastPathComponent): Playlists dir = \((try? fm.contentsOfDirectory(atPath: v.appendingPathComponent("Playlists").path)) ?? [])")
            }
            if let t = self.store.tracks.first(where: { $0.mediaKind == "music" }) {
                step("after: playCount(\(t.title)) = \(self.store.tracksById[t.id!]?.playCount ?? -1)")
            }
            step("sync cache = \(self.devices.transcodeCache.totalBytes) bytes")
            w.sourceList.select(.device(vols[0]))
            later(1) {
                shot("m8-3-device-after.png")
                w.deviceView.scrollToBottomForDemo()
                later(0.8) {
                    shot("m8-4-device-options.png")
                    // replace autofill, then check the manifest changed
                    let before = SyncManifest.read(volume: vols[0]).autofilledIds
                    var fin: NSObjectProtocol?
                    fin = NotificationCenter.default.addObserver(forName: .syncFinished, object: nil, queue: .main) { _ in
                        MainActor.assumeIsolated {
                            if let fin { NotificationCenter.default.removeObserver(fin) }
                            let after = SyncManifest.read(volume: vols[0]).autofilledIds
                            step("autofill replace: before=\(before.count) after=\(after.count) same=\(before == after)")
                            chapters()
                        }
                    }
                    self.devices.autofill(vols[0])
                }
            }
        }

        func chapters() {
            guard let book = self.store.tracks.first(where: { $0.fileExtension == "m4b" }), let id = book.id else {
                step("no m4b in the library; done"); log("demo done"); return
            }
            w.sourceList.select(.audiobooks)
            self.player.play(queue: [id], startAt: 0)
            later(3) {
                step("chapters: \(self.player.chapters.count) first=\(self.player.chapters.first?.title ?? "-") current=\(self.player.currentChapter?.title ?? "-")")
                shot("m8-5-chapter-lcd.png")
                self.player.nextChapter()
                later(1.2) {
                    step("after next chapter: index=\(self.player.currentChapterIndex ?? -1) t=\(String(format: "%.1f", self.player.currentTime)) lcd=\(w.lcdTextForDemo)")
                    shot("m8-6-chapter-next.png")
                    self.player.jumpToChapter(0)
                    later(1) {
                        step("jump to 0: index=\(self.player.currentChapterIndex ?? -1)")
                        ChapterListController.toggle(player: self.player, in: w.window)
                        later(1) {
                            if let pw = NSApp.windows.first(where: { $0.className.contains("Popover") }) { self.snapshot(pw, to: base.appendingPathComponent("m8-7-chapter-popover.png")) }
                            step("popover shown; done"); log("demo done")
                        }
                    }
                }
            }
        }
        // (importFinished observer above starts everything)
    }
}
