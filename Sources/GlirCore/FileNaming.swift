import Foundation

/// Builds library and device file paths. Names are kept safe for FAT32/exFAT SD cards,
/// so the same names work in the library and on players.
public enum FileNaming {
    static let illegal = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)

    public static func sanitize(_ s: String, maxLength: Int = 80) -> String {
        var scalars = String.UnicodeScalarView()
        for u in s.precomposedStringWithCanonicalMapping.unicodeScalars {
            scalars.append(illegal.contains(u) ? "_" : u)
        }
        var out = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasPrefix(".") { out.removeFirst() }
        if out.count > maxLength { out = String(out.prefix(maxLength)) }
        while let last = out.last, last == "." || last == " " { out.removeLast() }
        return out.isEmpty ? "_" : out
    }

    /// Library path. Music: `Artist/Album/[d-]NN Title.ext` (compilations under `Compilations/`).
    /// Audiobooks: `Audiobooks/Author/Book/NN Title.ext`.
    public static func relativePath(for t: Track, ext: String = "mp3") -> String {
        if t.isAudiobook { return "Audiobooks/" + bookPath(for: t, ext: ext) }
        return musicPath(for: t, ext: ext)
    }

    /// The book's title: album, else title.
    public static func bookTitle(_ t: Track) -> String {
        !t.album.isEmpty ? t.album : (!t.title.isEmpty ? t.title : "Unknown Book")
    }
    public static func bookAuthor(_ t: Track) -> String {
        !t.albumArtist.isEmpty ? t.albumArtist : (!t.artist.isEmpty ? t.artist : "Unknown Author")
    }
    /// "2 - Title" for a numbered series volume, else the plain title.
    public static func volumeName(_ t: Track) -> String {
        let title = sanitize(bookTitle(t), maxLength: 100)
        if !t.series.isEmpty, let n = t.seriesPart { return "\(n) - \(title)" }
        return title
    }

    /// Book folder: `Author/Book`, `Author/Series/N - Title` (series), or `Author - Book` (not nested).
    public static func bookFolder(for t: Track, nested: Bool = true) -> String {
        let author = bookAuthor(t)
        if !nested { return sanitize("\(author) - \(bookTitle(t))", maxLength: 120) }
        if !t.series.isEmpty { return "\(sanitize(author))/\(sanitize(t.series))/\(volumeName(t))" }
        return "\(sanitize(author))/\(sanitize(bookTitle(t)))"
    }

    /// A book held in one file: `Book.ext` / `N - Title.ext`. Otherwise `NN Part.ext`.
    /// With `single` nil it is guessed from the track number (none, or 1 of 1, means one file).
    public static func bookFile(for t: Track, ext: String, single: Bool? = nil) -> String {
        let one = single ?? (t.trackNumber == nil || (t.trackNumber == 1 && t.trackCount == 1))
        return one ? volumeName(t) + "." + ext : fileName(for: t, ext: ext)
    }

    /// `Author/Book/Book.ext` (single file), `Author/Book/NN Part.ext`, or the series layout
    /// `Author/Series/N - Title/N - Title.ext`. `Author - Book/…` when not nested.
    public static func bookPath(for t: Track, ext: String = "mp3", nested: Bool = true, single: Bool? = nil) -> String {
        bookFolder(for: t, nested: nested) + "/" + bookFile(for: t, ext: ext, single: single)
    }

    static func musicPath(for t: Track, ext: String) -> String {
        let folderArtist: String
        if t.compilation { folderArtist = "Compilations" }
        else if !t.albumArtist.isEmpty { folderArtist = t.albumArtist }
        else if !t.artist.isEmpty { folderArtist = t.artist }
        else { folderArtist = "Unknown Artist" }
        let album = t.album.isEmpty ? "Unknown Album" : t.album
        return "\(sanitize(folderArtist))/\(sanitize(album))/\(fileName(for: t, ext: ext))"
    }

    public static func fileName(for t: Track, ext: String = "mp3") -> String {
        var prefix = ""
        if let d = t.discNumber, (t.discCount ?? 0) > 1 { prefix = "\(d)-" }
        if let n = t.trackNumber { prefix += String(format: "%02d ", n) }
        let title = t.title.isEmpty ? "Untitled" : t.title
        return sanitize(prefix + title, maxLength: 100) + "." + ext
    }

    /// Appends " 2", " 3"… before the extension until `exists` returns false.
    public static func unique(_ relativePath: String, exists: (String) -> Bool) -> String {
        guard exists(relativePath) else { return relativePath }
        let ns = relativePath as NSString
        let base = ns.deletingPathExtension, ext = ns.pathExtension
        var n = 2
        while true {
            let candidate = "\(base) \(n).\(ext)"
            if !exists(candidate) { return candidate }
            n += 1
        }
    }
}
