import AppKit
import GlirCore

extension AppDelegate {
    private func tourEnv(_ k: String) -> String? { ProcessInfo.processInfo.environment[k] }

    /// M7 sharing tour. Run two throwaway instances (different GLIR_LIBRARY_ROOT):
    ///   serve:  GLIR_DEMO_SHARE=serve GLIR_SHARE=1 GLIR_SHARE_PASSWORD=pw GLIR_SHARE_REMOTE=1 GLIR_IMPORT=<mp3 dir> GLIR_DEMO_DIR=<out>
    ///   browse: GLIR_DEMO_SHARE=browse GLIR_SHARED_PASSWORD=pw [GLIR_SHARED_CONNECT=127.0.0.1:port,pw] GLIR_DEMO_DIR=<out>
    func shareTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        let w = mainWindow!
        let role = tourEnv("GLIR_DEMO_SHARE") ?? "serve"
        func step(_ s: String) { log("SHARE TOUR (\(role)): " + s) }

        if role == "serve" {
            var done = false
            NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard !done else { return }
                    done = true
                    self.store.sharing.apply()
                    later(2.5) {
                        step("sharing: \(self.store.sharing.statusText); remote url = \(self.store.sharing.remoteURL?.absoluteString ?? "-"); tracks=\(self.store.tracks.count)")
                        shot("s1-serve-main.png")
                        w.showSettings(nil)
                        later(1) {
                            if let win = w.settingsWindow.window { self.snapshot(win, to: base.appendingPathComponent("s2-settings-sharing.png")) }
                            step("settings snapshot done")
                        }
                    }
                }
            }
            return
        }

        // browse
        step("waiting for a shared library")
        func poll(_ n: Int) {
            if let lib = self.store.shared.libraries.first {
                step("found \(self.store.shared.libraries.count) library: “\(lib.name)” (\(lib.id))")
                w.sourceList.select(.shared(lib.id))
                shot("b1-sidebar.png")
                waitConnected(lib.id, 0)
            } else if n > 60 { step("NOT FOUND after 30s") } else { later(0.5) { poll(n + 1) } }
        }
        func waitConnected(_ id: String, _ n: Int) {
            guard let lib = self.store.shared.library(id) else { return }
            if lib.state == .connected {
                step("connected: \(lib.tracks.count) tracks, \(lib.playlists.count) playlists, first = \(lib.tracks.first?.title ?? "-")")
                later(1) {
                    shot("b2-shared-list.png")
                    w.setViewModeForDemo(1)
                    later(2.5) {
                        shot("b3-shared-albums.png")
                        w.setViewModeForDemo(2)
                        later(2.5) { shot("b4-shared-grid.png"); w.setViewModeForDemo(0); later(0.6) { playIt(lib) } }
                    }
                }
            } else if case .failed(let why) = lib.state { step("FAILED: \(why)") }
            else if n > 60 { step("connect timeout; state=\(lib.state)") } else { later(0.5) { waitConnected(id, n + 1) } }
        }
        func playIt(_ lib: SharedLibrary) {
            let ids = lib.tracks.compactMap(\.id)
            self.player.play(queue: ids, startAt: 0)
            later(4) {
                step("playing shared track \(String(describing: self.player.currentTrackId)) “\(self.player.currentTrack?.title ?? "-")” at \(String(format: "%.1f", self.player.currentTime))s isPlaying=\(self.player.isPlaying) (cached=\(self.player.currentTrack.map { self.store.shared.isCached($0) } ?? false))")
                shot("b5-shared-playing.png")
                // seek + next (prefetch of the next song)
                self.player.seek(toSeconds: 2)
                later(1.5) {
                    step("after seek: \(String(format: "%.1f", self.player.currentTime))s")
                    self.player.next()
                    later(4) {
                        step("next → \(self.player.currentTrack?.title ?? "-") at \(String(format: "%.1f", self.player.currentTime))s")
                        copyIt(lib)
                    }
                }
            }
        }
        func copyIt(_ lib: SharedLibrary) {
            let before = self.store.tracks.count
            let ids = Array(lib.tracks.prefix(2).compactMap(\.id))
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard self.store.tracks.count > before else { return }
                    if let token { NotificationCenter.default.removeObserver(token) }
                    let added = self.store.tracks.suffix(self.store.tracks.count - before)
                    step("copied to library: \(self.store.tracks.count - before) new tracks: " + added.map { "\($0.title) | \($0.artist) | art=\($0.hasArtwork) | \($0.relativePath)" }.joined(separator: "; "))
                    w.sourceList.select(.library)
                    later(1) { shot("b6-after-copy.png"); step("done") }
                }
            }
            step("copying \(ids.count) songs")
            self.store.shared.copyToLibrary(ids)
        }
        later(2) { poll(0) }
    }

    /// M7 radio tour: GLIR_DEMO_RADIO=<stream url> [GLIR_RADIO_SERVER=<fake radio-browser base url>] GLIR_DEMO_DIR=<out>
    func radioTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        func step(_ s: String) { log("RADIO TOUR: " + s) }
        let w = mainWindow!
        let stream = tourEnv("GLIR_DEMO_RADIO")!
        if let srv = tourEnv("GLIR_RADIO_SERVER").flatMap({ URL(string: $0) }) { w.radioView.server = srv }
        w.sourceList.select(.radioDirectory)
        later(2.5) {
            step("directory shows \(w.radioView.shownStations.count) stations: " + w.radioView.shownStations.prefix(3).map(\.name).joined(separator: ", "))
            shot("r1-directory.png")
            if let first = w.radioView.shownStations.first { w.radioView.favorites.add(first) }
            _ = w.radioView.addCustom(name: "Glir Test Radio", address: stream)
            w.sourceList.select(.radioFavorites)
            later(1) {
                step("favorites: \(w.radioView.favorites.stations.map(\.name))")
                shot("r2-favorites.png")
                if let st = w.radioView.favorites.stations.first(where: { $0.isCustom }) {
                    w.radioView.play(st)
                    later(5) {
                        let r = RadioPlayer.shared
                        step("playing=\(r.isPlaying) status=\(r.status) nowPlaying=“\(r.nowPlaying)” lcd=\(w.lcdTextForDemo)")
                        shot("r3-playing.png")
                        later(6) {
                            step("later nowPlaying=“\(r.nowPlaying)”")
                            shot("r4-playing-later.png")
                            self.player.togglePlayPause()
                            later(0.5) { step("after starting a song: radio active=\(r.isActive)"); step("done") }
                        }
                    }
                }
            }
        }
    }
}
