import AppKit
import GlirCore

/// Full-size embedded cover of the song that is playing (one-entry cache; reading the tag is quick).
@MainActor
enum CoverLoader {
    private static var cachedKey: String?
    private static var cachedImage: NSImage?

    static func image(for t: Track, store: LibraryStore) -> NSImage? {
        guard t.hasArtwork else { return nil }
        let key = "\(t.id ?? 0)-\(t.dateModified.timeIntervalSince1970)"
        if key == cachedKey { return cachedImage }
        let img = ArtworkReader.artwork(store.url(for: t)).flatMap { NSImage(data: $0) }
        cachedKey = key; cachedImage = img
        return img
    }
}
