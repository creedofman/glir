import AppKit
import GlirCore

extension AppDelegate {
    /// M4 tour: GLIR_IMPORT=<tones> GLIR_DEMO_MINI=1 GLIR_DEMO_DIR=<out> GLIR_LIBRARY_ROOT=/tmp/x
    /// MiniPlayer (both modes, search, Up Next), Now Playing, visualizer styles, large main window, Dock menu, status item.
    func miniTour(_ base: URL) {
        var clock = 0.0
        func step(_ dt: Double, _ f: @escaping @MainActor () -> Void) {
            clock += dt
            DispatchQueue.main.asyncAfter(deadline: .now() + clock) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ win: NSWindow?, _ name: String) { if let win { snapshot(win, to: base.appendingPathComponent(name)) } else { log("no window for \(name)") } }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                let p = self.player!, w = self.mainWindow!
                let ids = self.store.tracks.sorted { $0.trackNumber ?? 0 < $1.trackNumber ?? 0 }.compactMap(\.id)
                log("MINI tour: \(ids.count) tracks")
                step(0.5) {
                    var t = self.store.tracksById[ids[1]]!; t.rating = 80; try? self.store.db.update(t); self.store.reloadTracks()
                    p.play(queue: ids, startAt: 0)
                    p.playNext([ids[2]]); p.addToUpNext([ids[3]])
                    p.volume = 0.6
                }
                step(1.5) { p.seek(toSeconds: 31) }
                step(0.8) { Prefs.miniShowsArtwork = false; Prefs.miniOnTop = false; self.mini.show() }
                step(1.0) { shot(self.mini.window, "mini-compact.png"); log("MINI visible=\(self.mini.isShown) mainVisible=\(w.window?.isVisible == true) frame=\(self.mini.window!.frame)") }
                step(0.3) { self.mini.toggleArtwork() }
                step(0.8) { shot(self.mini.window, "mini-artwork.png"); log("MINI artwork frame=\(self.mini.window!.frame)") }
                step(0.2) { self.mini.toggleOnTop(); log("MINI on top level=\(self.mini.window!.level.rawValue) (floating=\(NSWindow.Level.floating.rawValue))"); self.mini.toggleOnTop() }
                step(0.3) { self.mini.demoSearch("tone") }
                step(0.8) { shot(self.mini.popoverWindow, "mini-search.png"); shot(self.mini.window, "mini-search-bar.png"); self.mini.closePopover(); self.mini.demoSearch("") }
                step(0.4) { self.mini.demoUpNext() }
                step(0.8) { shot(self.mini.popoverWindow, "mini-upnext.png"); self.mini.closePopover() }
                step(0.3) {
                    self.mini.hide()
                    log("MINI hidden: visible=\(self.mini.isShown) mainVisible=\(w.window?.isVisible == true)")
                }
                step(0.6) { shot(w.window, "main-with-mini-button.png") }
                // large main window (what full screen gives it)
                step(0.2) { w.window?.setFrame(NSRect(x: 0, y: 0, width: 2200, height: 1300), display: true) }
                step(0.8) { shot(w.window, "main-large.png"); w.window?.setFrame(NSRect(x: 100, y: 100, width: 1180, height: 720), display: true) }
                step(0.5) { self.nowPlaying.show(fullScreen: false); self.nowPlaying.window?.setFrame(NSRect(x: 50, y: 50, width: 1400, height: 880), display: true) }
                step(0.8) { shot(self.nowPlaying.window, "nowplaying-1400.png"); self.nowPlaying.window?.setFrame(NSRect(x: 50, y: 50, width: 700, height: 520), display: true) }
                step(0.6) { shot(self.nowPlaying.window, "nowplaying-700.png"); self.nowPlaying.exit() }
                for (i, name) in ["spectrum", "waveform", "both"].enumerated() {
                    step(0.3) { self.visualizer.setStyle(i); self.visualizer.show() }
                    step(1.2) { shot(self.visualizer.window, "visualizer-\(name).png") }
                }
                step(0.3) { self.visualizer.window?.setFrame(NSRect(x: 0, y: 0, width: 1920, height: 1080), display: true) }
                step(0.8) { shot(self.visualizer.window, "visualizer-large.png"); self.visualizer.window?.close() }
                step(0.3) {
                    Prefs.menuBarItem = true
                    NotificationCenter.default.post(name: .extrasSettingsChanged, object: nil)
                    log("STATUS item visible=\(self.statusItem.isVisible) title=\(self.statusItem.title)")
                    var parts: [String] = []
                    for i in self.applicationDockMenu(NSApp)?.items ?? [] {
                        if i.isSeparatorItem { parts.append("-"); continue }
                        var d = i.title
                        if let sub = i.submenu {
                            let subs: [String] = sub.items.map { $0.title + ($0.state == .on ? "*" : "") }
                            d += " [" + subs.joined(separator: "|") + "]"
                        }
                        parts.append(d)
                    }
                    log("DOCK: " + parts.joined(separator: " / "))
                    Prefs.menuBarItem = false
                    NotificationCenter.default.post(name: .extrasSettingsChanged, object: nil)
                    log("STATUS after off visible=\(self.statusItem.isVisible)")
                }
                step(0.3) { self.mainWindow.showSettings(nil); }
                step(0.6) { shot(NSApp.windows.first { $0.title == "Glir Settings" }, "settings.png") }
                step(0.2) { log("demo done (app left running for scripting checks)") }
            }
        }
    }
}

extension AppDelegate {
    /// Scripting check without needing macOS Automation approval for an external osascript:
    /// GLIR_IMPORT=<tones> GLIR_DEMO_SCRIPT=<file.applescript> runs the script inside this (throwaway) instance after import + play.
    func scriptTour(_ path: String) {
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                let ids = self.store.tracks.sorted { $0.title < $1.title }.compactMap(\.id)
                self.player.play(queue: ids, startAt: 0)
                self.store.createPlaylist(name: "Tone Mix", trackIds: Array(ids.prefix(3)))
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated {
                    var err: NSDictionary?
                    guard let s = NSAppleScript(contentsOf: URL(fileURLWithPath: path), error: &err) else { log("SCRIPT load failed: \(String(describing: err))"); return }
                    var runErr: NSDictionary?
                    let r = s.executeAndReturnError(&runErr)
                    log("SCRIPT result:\n\(r.stringValue ?? "-")")
                    if let runErr { log("SCRIPT error: \(runErr)") }
                    log("demo done")
                } }
            }
        }
    }

    /// Mini player with radio: GLIR_DEMO_MINI_RADIO=<stream url> GLIR_DEMO_DIR=<out> GLIR_LIBRARY_ROOT=/tmp/x
    func miniRadioTour(_ base: URL) {
        var clock = 0.0
        func step(_ dt: Double, _ f: @escaping @MainActor () -> Void) {
            clock += dt
            DispatchQueue.main.asyncAfter(deadline: .now() + clock) { MainActor.assumeIsolated { f() } }
        }
        let r = RadioPlayer.shared
        func shot(_ n: String) {
            log("MINI RADIO \(n): active=\(r.isActive) playing=\(r.isPlaying) \(self.mini.demoState)")
            if let w = self.mini.window { snapshot(w, to: base.appendingPathComponent(n)) }
        }
        let url = ProcessInfo.processInfo.environment["GLIR_DEMO_MINI_RADIO"]!
        step(1.5) { Prefs.miniShowsArtwork = true; Prefs.miniOnTop = false; self.mini.show() }
        step(0.5) { r.play(RadioStation(name: "Glir Test Radio", url: url, isCustom: true)) }
        step(0.2) { shot("mr0-connecting.png") }
        step(5) { shot("mr1-playing.png") }
        step(0.2) { self.mini.demoPressPlay() }
        step(1) { shot("mr2-paused.png") }
        step(0.2) { self.mini.demoPressPlay() }
        step(1.5) { shot("mr3-resumed.png") }
        step(0.2) { r.stop() }
        step(0.8) { shot("mr4-stopped.png"); log("MINI RADIO done") }
    }
}
