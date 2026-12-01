import AppKit
import GlirCore

extension AppDelegate {
    /// M6 tour: GLIR_LIBRARY_ROOT=/tmp/x GLIR_DEMO_DIR=<out> GLIR_DEMO_PODCASTS=<feed url> [GLIR_DEMO_DEVICE=/Volumes/GLIRTEST] [GLIR_DEMO_PODCAST_SEARCH=<term>]
    /// Subscribe to a local feed, download, play (resume, 95% → played), filter, delete rules, OPML, device page.
    func podcastTour(_ base: URL) {
        let env = ProcessInfo.processInfo.environment
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        let w = mainWindow!
        let pm = store.podcasts
        guard let feed = env["GLIR_DEMO_PODCASTS"].flatMap({ URL(string: $0) }) else { log("podcast tour: bad feed url"); return }
        func step(_ name: String) { log("PODCAST TOUR: " + name) }

        func waitDownloads(_ then: @escaping @MainActor () -> Void) {
            func poll(_ n: Int) {
                if pm.downloading.isEmpty || n > 60 { then() } else { later(0.5) { poll(n + 1) } }
            }
            later(0.3) { poll(0) }
        }

        step("subscribe")
        Task { @MainActor in
            do {
                let p = try await pm.subscribe(to: feed, policy: .manual)
                let eps = try store.db.episodes(podcastId: p.id!)
                log("subscribed: \(p.title) by \(p.author), \(eps.count) episodes, art=\(p.artworkURL), etag=\(p.etag), checked=\(String(describing: p.lastChecked))")
                w.sourceList.select(.podcasts)
                w.podcastsView.select(showId: p.id!)
                later(1.5) { shot("p1-subscribed.png"); log("music view count (should exclude podcasts): \(self.store.tracks.filter { $0.mediaKind == MediaKind.music }.count) music / \(self.store.tracks.count) tracks")
                    // download the two newest
                    let newest = PodcastPolicy.sorted(eps, by: .newestFirst).prefix(2)
                    for e in newest { pm.enqueueDownload(e.id!) }
                    later(0.4) { shot("p2-downloading.png") }
                    waitDownloads {
                        step("downloaded")
                        let dl = (try? self.store.db.episodes(podcastId: p.id!))?.filter(\.downloaded) ?? []
                        log("downloaded: \(dl.count): " + dl.map { "\($0.localPath ?? "?") track=\($0.trackId ?? -1)" }.joined(separator: "; "))
                        let kinds = dl.compactMap { $0.trackId.flatMap { self.store.tracksById[$0] } }.map { "\($0.mediaKind)/\(Int($0.duration))s" }
                        log("track kinds: \(kinds)")
                        w.podcastsView.reload()
                        later(0.8) { shot("p3-downloaded.png")
                            // play newest downloaded; resume + speed + 95%
                            let first = PodcastPolicy.sorted(dl, by: .newestFirst)[0]
                            let tid = first.trackId!
                            self.store.setBookmark(tid, 8)
                            w.podcastsView.play(row: 0)
                            later(2) {
                                log("playing podcast: track=\(String(describing: self.player.currentTrackId)) at \(String(format: "%.1f", self.player.currentTime))s of \(String(format: "%.1f", self.player.duration))s (bookmark was 8 → should resume near 10)")
                                self.player.setAudiobookSpeed(1.5)
                                let p0 = self.player.currentTime
                                later(2) {
                                    log("spoken-word speed 1.5x: advanced \(String(format: "%.2f", self.player.currentTime - p0))s in 2s wall")
                                    self.player.setAudiobookSpeed(1)
                                    self.player.seek(toFraction: 0.96)
                                    later(7) {
                                        let e = try? self.store.db.episode(id: first.id!)
                                        log("after 96% seek: played=\(e?.played ?? false) position=\(e?.position ?? -1)")
                                        self.player.togglePlayPause()
                                        w.podcastsView.reload()
                                        later(0.6) { shot("p4-played.png")
                                            w.podcastsView.setFilter(unplayed: true)
                                            later(0.6) { shot("p5-unplayed-filter.png"); w.podcastsView.setFilter(unplayed: false)
                                                self.podcastTourPart2(base, p, later: later, shot: shot, step: step)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            } catch { log("podcast tour: subscribe failed: \(error)") }
        }
    }

    private func podcastTourPart2(_ base: URL, _ p: Podcast, later: @escaping (Double, @escaping @MainActor () -> Void) -> Void,
                                  shot: @escaping (String) -> Void, step: @escaping (String) -> Void) {
        let w = mainWindow!
        let pm = store.podcasts
        step("delete rule + conditional GET")
        var q = (try? store.db.podcast(id: p.id!)) ?? p
        q.deleteMode = .afterPlayed
        try? store.db.updatePodcast(q)
        pm.cleanup()
        let dl = (try? store.db.episodes(podcastId: p.id!)) ?? []
        log("after delete-after-played cleanup: downloaded=\(dl.filter(\.downloaded).count) played=\(dl.filter(\.played).count) files=\(((try? FileManager.default.contentsOfDirectory(atPath: LibraryPaths.media.appendingPathComponent("Podcasts/\(q.title)").path)) ?? []).count)")
        Task { @MainActor in
            await pm.refresh(p.id!)
            let r = try? self.store.db.podcast(id: p.id!)
            log("refresh with validators: lastError='\(r?.lastError ?? "?")' etag='\(r?.etag ?? "")' (server should answer 304 when unchanged)")
            // OPML
            let opml = base.appendingPathComponent("subscriptions.opml")
            try? pm.exportOPML(to: opml)
            log("opml exported: \((try? String(contentsOf: opml, encoding: .utf8)) ?? "failed")")
            if let d = try? Data(contentsOf: opml) {
                let r = await pm.importOPML(d)
                log("opml re-import: added=\(r.added) skipped=\(r.skipped) failed=\(r.failed)")
            }
            step("sheets")
            w.podcastsView.reload()
            w.podcastsView.subscribeClicked()
            later(0.6) {
                if let term = ProcessInfo.processInfo.environment["GLIR_DEMO_PODCAST_SEARCH"] { w.podcastsView.subscribeSheet?.setText(term); w.podcastsView.subscribeSheet?.search() }
                later(4) {
                    if let sw = w.podcastsView.subscribeSheet?.window { self.snapshot(sw, to: base.appendingPathComponent("p6-subscribe-sheet.png")) }
                    w.podcastsView.subscribeSheet?.cancel()
                    later(0.5) {
                        w.podcastsView.openSettingsForDemo()
                        later(0.6) {
                            if let sw = w.podcastsView.settingsSheet?.window { self.snapshot(sw, to: base.appendingPathComponent("p7-settings-sheet.png")) }
                            w.podcastsView.settingsSheet?.window.sheetParent?.endSheet(w.podcastsView.settingsSheet!.window)
                            self.podcastTourDevice(base, later: later, shot: shot)
                        }
                    }
                }
            }
        }
    }

    private func podcastTourDevice(_ base: URL, later: @escaping (Double, @escaping @MainActor () -> Void) -> Void, shot: @escaping (String) -> Void) {
        let w = mainWindow!
        guard let dev = ProcessInfo.processInfo.environment["GLIR_DEMO_DEVICE"] else { log("demo done"); return }
        let url = URL(fileURLWithPath: dev, isDirectory: true)
        devices.rescan()
        do { try devices.setUp(url, name: "Test Y2", profile: .innioasisY2) } catch { log("setup failed \(error)") }
        // make sure there's an unplayed downloaded episode to sync
        for e in (try? store.db.podcasts()) ?? [] {
            for ep in ((try? store.db.episodes(podcastId: e.id!)) ?? []) where !ep.downloaded && !ep.played { store.podcasts.enqueueDownload(ep.id!); break }
        }
        later(2) {
            self.devices.updateSettings(url) { $0.scope = .nothing; $0.audiobookScope = .nothing; $0.podcastScope = .everything }
            w.sourceList.select(.device(url))
            later(1) { shot("p8-device-podcasts.png")
                var done: NSObjectProtocol?
                done = NotificationCenter.default.addObserver(forName: .syncFinished, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        if let done { NotificationCenter.default.removeObserver(done) }
                        log("sync finished: \(self.devices.lastError ?? "ok")"); w.deviceView.scrollToBottomForDemo()
                        let files = (FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String]) ?? []
                        log("device files: " + files.filter { $0.hasSuffix(".mp3") || $0.hasSuffix(".m4a") }.joined(separator: "; "))
                        later(1) { shot("p9-device-synced.png"); log("demo done") }
                    }
                }
                self.devices.sync(url)
            }
        }
    }
}
