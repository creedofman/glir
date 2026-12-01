import Foundation
import GlirCore

/// Sound Check: measures loudness in the background for songs that don't have it yet (one at a time, lowest priority).
@MainActor
final class LoudnessScanner {
    private let store: LibraryStore
    private var running = false
    private var failed = Set<Int64>()

    init(store: LibraryStore) {
        self.store = store
        NotificationCenter.default.addObserver(forName: .importFinished, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
    }

    func scan() {
        guard !running, ExternalTools.ffmpeg != nil else { return }
        let pending = store.tracks.filter { $0.loudness == nil && !failed.contains($0.id ?? -1) && $0.id != nil }
        guard !pending.isEmpty else { return }
        running = true
        let jobs = pending.map { ($0.id!, store.url(for: $0)) }
        log("sound check: analysing \(jobs.count) song(s) in the background")
        Task.detached(priority: .background) { [weak self] in
            for (id, url) in jobs {
                let l = LoudnessAnalyzer.analyze(url)
                await MainActor.run {
                    guard let self else { return }
                    if let l { self.store.setLoudness(id, l) } else { self.failed.insert(id) }
                }
            }
            await MainActor.run { self?.running = false; self?.scan() }
        }
    }
}
