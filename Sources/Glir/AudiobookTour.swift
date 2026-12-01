import AppKit
import GlirCore

extension AppDelegate {
    /// Audiobook tour (throwaway library only):
    ///   GLIR_LIBRARY_ROOT=/tmp/x GLIR_DEMO_AB=1 GLIR_IMPORT=<dir named Audiobooks> GLIR_DEMO_DEVICE=/Volumes/GLIRTEST GLIR_DEMO_DIR=<out>
    /// Adopts whatever is already in the device's Audiobooks folder, then syncs all books.
    func audiobookTour(_ base: URL) {
        func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { f() } }
        }
        func shot(_ n: String) { snapshotWindow(to: base.appendingPathComponent(n)) }
        func step(_ s: String) { log("AB TOUR: " + s) }
        let w = mainWindow!
        guard let dev = ProcessInfo.processInfo.environment["GLIR_DEMO_DEVICE"] else { step("no GLIR_DEMO_DEVICE"); return }
        let url = URL(fileURLWithPath: dev, isDirectory: true)
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let token { NotificationCenter.default.removeObserver(token) }
                for t in self.store.tracks {
                    step("library: \(t.relativePath) kind=\(t.mediaKind) author=\(t.albumArtist) album=\(t.album) series=\(t.series) #\(t.seriesPart.map(String.init) ?? "-") title=\(t.title) art=\(t.hasArtwork)")
                }
                self.devices.rescan()
                do { try self.devices.setUp(url, name: "Test Y2", profile: .innioasisY2) } catch { step("setup failed \(error)") }
                self.devices.updateSettings(url) { $0.scope = .nothing; $0.audiobookScope = .everything }
                Task { @MainActor in
                    if let r = await self.devices.scanForAdoption(url) {
                        step("adopt scan: matched \(r.matched.count): " + r.matched.map { "\($0.file.path) -> \($0.tracks.map(\.title)) [\($0.reason)]" }.joined(separator: "; "))
                        step("adopt scan: unmatched \(r.unmatched.count): " + r.unmatched.map(\.path).joined(separator: "; "))
                        self.devices.adopt(r, on: url)
                    }
                    w.sourceList.select(.device(url))
                    later(1.5) {
                        shot("30-device-before-sync.png")
                        var done: NSObjectProtocol?
                        done = NotificationCenter.default.addObserver(forName: .syncFinished, object: nil, queue: .main) { _ in
                            MainActor.assumeIsolated {
                                if let done { NotificationCenter.default.removeObserver(done) }
                                step("sync finished: \(self.devices.lastError ?? "ok"); notes: \(self.devices.lastNotes)")
                                later(1.5) { shot("31-device-synced.png"); w.deviceView.scrollToBooksForDemo(); later(1) { shot("32-device-books-options.png"); step("demo done") } }
                            }
                        }
                        self.devices.sync(url)
                    }
                }
            }
        }
    }
}
