# Third-party software, data and services

Glir's own source code, icon and branding are MIT-licensed (see `LICENSE`). Glir uses the components below, each under its own terms. None of them are copied into this repository except where noted.

## Libraries (compiled in)
| Component | Use | License |
|---|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | SQLite database for the library | MIT. Fetched by Swift Package Manager; version pinned in `Package.resolved`. |

## Bundled tools (inside Glir.app and the release DMG; not in this repository)
Release builds run these as separate programs and ship them unmodified. `scripts/fetch-ffmpeg.sh` and `scripts/fetch-fpcalc.sh` download pinned versions and verify their SHA-256 (`vendor/ffmpeg.sha256`, and in the script) before bundling; they are git-ignored.
| Tool | Use | License | Source |
|---|---|---|---|
| [FFmpeg](https://ffmpeg.org) 9.1 `ffmpeg`, `ffprobe` (static builds: x86_64 from [evermeet.cx](https://evermeet.cx/ffmpeg/), arm64 from [osxexperts.net](https://www.osxexperts.net)) | Converting, tagging, chapters, CD ripping | These builds enable GPL components, so they are distributed under the **GNU GPL v3** (both builds are configured with `--enable-gpl --enable-version3` and no non-free parts; FFmpeg itself is LGPL 2.1+). Run `ffmpeg -version` for each build's exact configuration. | FFmpeg source: [ffmpeg.org/download.html](https://ffmpeg.org/download.html) (matching release tarball, 9.1). Build recipes and statically linked libraries are listed by the build providers. A written offer: open an issue at github.com/creedofman/glir and the maintainer will provide or point to the corresponding source for any bundled binary. |
| [LAME](https://lame.sourceforge.io) (inside the FFmpeg builds) | MP3 encoding | LGPL 2.0+ | lame.sourceforge.io |
| Other libraries statically linked into those FFmpeg builds (for example x264, x265, libvpx, opus, vorbis, as the provider enables them) | Codecs | GPL / LGPL / BSD, each its own terms | See the provider's build page |
| [Chromaprint](https://github.com/acoustid/chromaprint) 1.6.2 `fpcalc` | Audio fingerprints for Identify by Sound | LGPL 2.1 (the release binary also contains FFmpeg, LGPL) | github.com/acoustid/chromaprint (tag v1.6.2) |

If you build Glir from source without running the fetch scripts, Glir uses Homebrew's `ffmpeg` and `chromaprint` if installed.

## Online services and data
| Service | Use | Terms |
|---|---|---|
| [MusicBrainz](https://musicbrainz.org) | Album, track and disc-ID lookups | Core data is CC0; supplementary data such as tags and genres is CC BY-NC-SA 3.0. Glir follows the rate limit (1 request/second) and sends an identifying User-Agent. The JSON fixtures in `Tests/GlirCoreTests/Fixtures` are MusicBrainz API responses. |
| [Cover Art Archive](https://coverartarchive.org) | Album artwork | Images are owned by their respective rights holders. Glir downloads them on request into your own files and redistributes none. |
| [AcoustID](https://acoustid.org) | Identifying songs by sound | Free for non-commercial use with your own application key. The key is stored in your Mac's preferences and never in this repository. |

## Names
- **Glir** is the Sindarin word *glîr* ("song, poem") from J.R.R. Tolkien's invented languages. Glir is not affiliated with or endorsed by the Tolkien Estate, Middle-earth Enterprises, or any of their licensees.
- **Innioasis** and **Y2** belong to their owner. Glir is an independent project that supports their file layout; it isn't affiliated with them.
- **iTunes** and **iPod** are trademarks of Apple Inc. They're mentioned only to describe Glir's inspiration; Glir has no connection to Apple.
