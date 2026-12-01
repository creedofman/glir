import AppKit
import GlirCore

extension AppDelegate {
    /// M9 tour (throwaway library only), with a folder from scripts/make-genius-demo.sh:
    ///   GLIR_LIBRARY_ROOT=/tmp/x GLIR_DEMO_M9=1 GLIR_IMPORT=<demo dir> GLIR_DEMO_DIR=<out>
    func m9Tour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        func step(_ s: String) { log("M9 TOUR: " + s) }
        let w = mainWindow!
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                step("imported \(self.store.tracks.count) tracks")
                later(1) { begin() }
            }
        }

        func begin() {
            let all = store.tracks.filter { $0.mediaKind == "music" }
            guard let seed = all.first(where: { $0.title == "Signal Fires Song 1" }) else { step("seed not found"); return }
            // listening history: the Jazz and Folk songs were played in the same sessions as the seed
            let jazz = all.filter { $0.genre == "Jazz" }.prefix(2), folk = all.filter { $0.genre == "Folk" }.prefix(1)
            var when = Date().addingTimeInterval(-86400 * 3)
            for _ in 0..<3 {
                for t in [seed] + Array(jazz) + Array(folk) {
                    try? store.db.markPlayed(id: t.id!, at: when); when = when.addingTimeInterval(240)
                }
                when = when.addingTimeInterval(7200)
            }
            store.reloadTracks()
            for (i, var t) in store.tracks.enumerated() where t.mediaKind == "music" { t.rating = [0, 60, 80, 100, 40][i % 5]; try? store.db.update(t) }
            store.reloadTracks()
            w.sourceList.select(.library)
            later(0.8) {
                w.activeSelectionForDemo(select: seed.id!)
                w.startGenius(nil)
                later(1.2) {
                    let g = self.store.genius
                    step("genius seed=\(g.seedTrack?.title ?? "-") count=\(g.tracks.count) first=\(g.tracks.first?.title ?? "-")")
                    step("top 8: " + g.tracks.prefix(8).map { "\($0.title) [\($0.genre) \($0.year ?? 0)]" }.joined(separator: "; "))
                    step("coPlay jazz in top 12: \(g.tracks.prefix(12).contains { $0.genre == "Jazz" })")
                    shot("m9-1-genius-playlist.png")
                    mixes()
                }
            }
        }

        func mixes() {
            let m = store.genius.mixes
            step("mixes: " + m.map { "\($0.title) (\($0.trackIds.count)/\($0.available))" }.joined(separator: ", "))
            guard let first = m.first(where: { $0.title.contains("Rock 90s") }) ?? m.first else { return }
            w.sourceList.select(.mix(first.id))
            later(1) {
                shot("m9-2-mix.png")
                let before = self.store.genius.mixTracks(first.id).compactMap(\.id)
                self.store.genius.regenerateMixes()
                later(0.5) {
                    let after = self.store.genius.mixTracks(first.id).compactMap(\.id)
                    step("regenerate changed order/selection: \(before != after)")
                    w.playGenerated(shuffle: true)
                    later(1) {
                        step("shuffle=\(self.player.shuffle) playing=\(self.player.currentTrack?.title ?? "-")")
                        w.sourceList.select(.library)
                        w.toggleGeniusSidebar(nil)
                        later(1.2) {
                            step("related items: \(w.relatedItemsForDemo.prefix(5).map(\.title))")
                            shot("m9-3-related-sidebar.png")
                            w.sourceList.select(.genius)
                            later(0.8) {
                                w.saveGeneratedAsPlaylist()
                                later(0.8) {
                                    step("saved playlist: \(self.store.playlists.last?.name ?? "-") with \(self.store.playlists.last?.id.map { self.store.trackIds(inPlaylist: $0).count } ?? 0) songs")
                                    shot("m9-4-saved-playlist.png")
                                    step("DONE")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
