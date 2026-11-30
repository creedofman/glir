# Third-party software, data and services

Glir's own source code, icon and branding are MIT-licensed (see `LICENSE`). Glir uses the components below, each under its own terms. None of them are copied into this repository except where noted.

## Libraries (compiled in)
| Component | Use | License |
|---|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | SQLite database for the library | MIT. Fetched by Swift Package Manager; version pinned in `Package.resolved`. |

## External tools (not included in this repository)
| Tool | Use | License | How Glir gets it |
|---|---|---|---|
| [FFmpeg](https://ffmpeg.org) with LAME | Converting to MP3 and ripping CDs | LGPL/GPL, depending on the build | You install it (`brew install ffmpeg`). Glir runs it as a separate program. |
| [Chromaprint](https://github.com/acoustid/chromaprint) `fpcalc` | Audio fingerprints for Identify by Sound | LGPL 2.1 (the release binary also contains FFmpeg, LGPL) | `scripts/fetch-fpcalc.sh` downloads the official release binary, checks its SHA-256, and puts it in `vendor/` (git-ignored). The build bundles it unmodified inside `Glir.app`. Its source code is at the link. |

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
