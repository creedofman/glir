# Third-party software, data and services

Glir's own source code, icon and branding are MIT-licensed (`LICENSE`, copy in `licenses/Glir-MIT.txt`). Glir uses the components below, each under its own terms. The full licence texts are in the [`licenses/`](licenses/) folder, which is also inside the app (`Glir.app/Contents/Resources/licenses`) and on the release DMG.

This file describes how each component is used. It is a good-faith summary, not legal advice; the licence texts and the upstream projects are authoritative.

## 1. Library compiled into Glir

| | |
|---|---|
| **GRDB.swift** 7.12.1 (pinned in `Package.resolved`) | SQLite database layer for the library. |
| Licence | MIT, text in `licenses/GRDB-MIT.txt` |
| Copyright | (C) 2015-2025 Gwendal Roué |
| Project | https://github.com/groue/GRDB.swift |
| Use | Fetched by Swift Package Manager at build time and linked into the Glir executable. Not copied into this repository. |

## 2. Programs bundled in the app (separate executables, not linked)

Release builds contain `ffmpeg`, `ffprobe` and `fpcalc` in `Glir.app/Contents/Resources`. Glir starts them as **separate processes** (command line, standard streams and files) and does not link against them, so Glir's own code stays MIT. They are shipped **unmodified** exactly as downloaded; `scripts/fetch-ffmpeg.sh` and `scripts/fetch-fpcalc.sh` verify SHA-256 checksums (`vendor/ffmpeg.sha256`, and in the script) and the binaries are git-ignored. The only change Glir makes is to re-sign them (ad-hoc or Developer ID) and merge the two architectures with `lipo`. If an upstream download site is unavailable, the build takes the same universal binaries from an earlier Glir release DMG (pinned by SHA-256), so what ships is identical.

### FFmpeg 9.1 (`ffmpeg`, `ffprobe`)
| | |
|---|---|
| Licence | **GNU GPL v3** as shipped (`licenses/GPL-3.0.txt`). Both builds are configured with `--enable-gpl --enable-version3` and no `--enable-nonfree`. FFmpeg's own code is LGPL 2.1+ (`licenses/LGPL-2.1.txt`); enabling GPL components makes the combined binary GPL. |
| Copyright | (C) 2000-2026 the FFmpeg developers |
| Project | https://ffmpeg.org |
| Use | Format conversion to MP3/AAC, tag and chapter writing, CD ripping, probing (ffprobe). |
| Built by third parties | Intel (x86_64): static build from https://evermeet.cx/ffmpeg/ ("tessus" builds). Apple silicon (arm64): static build from https://www.osxexperts.net/. The two are combined into one universal binary. Glir did not compile them. |
| Statically linked libraries | The providers enable many libraries. The exact configuration of each shipped slice is recorded in the release asset `glir-third-party-sources-<version>.tar.gz` (`build-config/`), and can be shown with `ffmpeg -version`. It includes, among others, **LAME** (libmp3lame, LGPL), **x264** and **x265** (GPL), **libvidstab** and **Rubber Band** (GPL), libvpx, libaom, dav1d, Opus, Vorbis, Theora, libwebp, libass, FreeType, HarfBuzz, soxr and zimg (BSD/MIT/ISC/LGPL/MPL, each under its own licence). Their licences are covered by the GPL v3 for the combined work; the individual texts are in each project's source. |

### LAME (inside the FFmpeg builds)
| | |
|---|---|
| Licence | LGPL (the LAME `COPYING` file is the GNU Library General Public License v2; "v2 or later" applies as in the source headers). Text: `licenses/LGPL-2.0-LAME-COPYING.txt`. LAME is used inside the GPL v3 FFmpeg binary. |
| Copyright | The LAME Project and contributors |
| Project | https://lame.sourceforge.io |
| Use | MP3 encoding (V0 by default) via `libmp3lame` inside `ffmpeg`. |

### Chromaprint 1.6.2 (`fpcalc`)
| | |
|---|---|
| Licence | Chromaprint's own code is **MIT** (Copyright (C) 2010-2016 Lukas Lalinsky). The project also includes parts of FFmpeg (LGPL 2.1), and upstream states that **as a whole, Chromaprint should be considered LGPL 2.1** (`licenses/LGPL-2.1.txt`, `licenses/Chromaprint-LICENSE.md`). The official macOS release build uses Apple's vDSP (Accelerate) for the FFT (not the GPL-licensed FFTW) and a small static FFmpeg 8.0 audio-only build ([acoustid/ffmpeg-build](https://github.com/acoustid/ffmpeg-build), tag `v8.0-1`) for decoding. We checked `fpcalc -version` ("FFmpeg Lavc62.11.100 ...") and the linked libraries (`otool -L`: system libraries and Accelerate only). We have not audited that FFmpeg build's configure flags beyond what upstream's `package/build.sh` shows, and treat the binary as LGPL 2.1, not GPL. |
| Project | https://github.com/acoustid/chromaprint |
| Binary | `chromaprint-fpcalc-1.6.2-macos-{x86_64,arm64}.tar.gz` from the project's GitHub release `v1.6.2` (unmodified). |
| Use | Audio fingerprints for *Identify by Sound*. |

### Written offer of source code
For every binary above that is licensed under the GPL or LGPL, the **corresponding source** is available as follows.

1. **Release assets.** Each GitHub release of Glir carries `glir-third-party-sources-<version>.tar.gz` (with a `.sha256`). It contains, with SHA-256 checksums pinned in `vendor/sources.sha256`:
   - `ffmpeg-9.1.tar.xz`, the FFmpeg 9.1 source from ffmpeg.org;
   - `lame-3.100.tar.gz`, the LAME source;
   - `chromaprint-1.6.2.tar.gz`, the Chromaprint source, and `ffmpeg-build-v8.0-1.tar.gz` plus `ffmpeg-8.0.tar.xz`, the recipe and source of the FFmpeg that `fpcalc` uses to decode;
   - `build-config/`: the configure line of each shipped `ffmpeg`/`ffprobe` slice, extracted from the binaries;
   - `SOURCES.txt`, listing the above and the provider pages.
2. **Build recipes.** The recipes and exact versions of the *other* libraries linked into the evermeet.cx and osxexperts.net builds (x264, x265, and so on) are maintained by those providers (https://evermeet.cx/ffmpeg/, https://www.osxexperts.net/). They do not publish a complete, versioned source bundle that we could verify and re-host, and Glir has not recompiled the binaries, so **we do not claim the tarball above is a complete build recipe for those binaries**. For those libraries, ask us (below) and we will obtain the corresponding source from the provider or the upstream project, or replace the binary with one we build ourselves.
3. **Written offer.** For at least three years from the date of each release, and for as long as that release is offered for download, we will give any third party, on request and for no more than the cost of physical distribution, a copy of the complete corresponding source for any GPL or LGPL binary in that release. Contact: open an issue at https://github.com/creedofman/glir/issues (or a private security advisory if you prefer not to be public) naming the Glir version and the binary.
4. **You can also replace the tools.** Glir uses an `ffmpeg`/`ffprobe`/`fpcalc` from `Glir.app/Contents/Resources` when present, and otherwise from Homebrew; you may substitute your own builds.

If you build Glir from source without running the fetch scripts, Glir uses Homebrew's `ffmpeg` and `chromaprint` if installed (see the README).

## 3. Online services and data

Glir contacts these only for lookups you start, and for features you turn on (see the README's *Privacy* section). Glir is not affiliated with, endorsed by or sponsored by any of them. You are responsible for using them in line with their terms.

| Service | Use in Glir | Terms and attribution |
|---|---|---|
| [MusicBrainz](https://musicbrainz.org) | Album, track and disc-ID lookups; optional Genius similar-artist hints. | Core data is CC0; supplementary data (tags, genres, ratings) is CC BY-NC-SA 3.0. Glir sends an identifying User-Agent and keeps to the 1 request per second limit. The JSON fixtures in `Tests/GlirCoreTests/Fixtures` are recorded MusicBrainz API responses. |
| [Cover Art Archive](https://coverartarchive.org) | Album artwork. | Images belong to their rights holders and are shown under the CAA's terms. Glir downloads a cover on request into your own files and redistributes none. |
| [AcoustID](https://acoustid.org) | Identifying songs by sound with Chromaprint fingerprints. | Free for non-commercial use with your own application key (stored in the macOS Keychain, never in this repository). See acoustid.org for the terms that apply to its data. |
| Audible (public catalog search, `api.audible.com`), [Audnexus](https://api.audnex.us) | Audiobook details (title, author, narrator, series, description, cover) by *Look Up Audiobook…*. | **Unofficial, community or undocumented interfaces.** Glir has no relationship with Audible, Amazon or the Audnexus maintainers, and these services may change, limit or stop working at any time. Their data may be subject to the owners' terms; you are responsible for your use of them, and for keeping lookups to a personal, non-abusive scale. Glir sends at most one request per second per provider. |
| [Open Library](https://openlibrary.org) | Book details and covers. | Data is available under Open Library's terms (open data dumps are CC0; covers belong to their owners). Glir identifies itself with a User-Agent that includes a contact URL. |
| [Hardcover](https://hardcover.app) | Optional book details. | Only used when you save your **own** Hardcover API key (Keychain). Use is subject to Hardcover's API terms and attribution requirements; the key belongs to you. |
| [radio-browser.info](https://www.radio-browser.info) | Internet radio station directory. | Community directory; station streams belong to their broadcasters. |
| Apple Podcasts directory (iTunes Search API) | Podcast search when subscribing. | Lookup only. Feeds and episodes belong to their publishers. |
| [ListenBrainz Labs](https://labs.listenbrainz.org) | Optional similar-artist hints for Genius-style playlists (switchable under Controls). | Anonymous read-only requests, cached 60 days. ListenBrainz data is CC0 / as described by the MetaBrainz Foundation. |
| [AccurateRip](http://www.accuraterip.com) | Optional verification of CD rips against the community database. | Read-only lookups over plain HTTP (the app declares an ATS exception for this host); the database belongs to its maintainers. |

## 4. Names, marks and artwork

- **Glir** is the Sindarin word *glîr* ("song, poem") from J.R.R. Tolkien's invented languages. Glir is not affiliated with or endorsed by the Tolkien Estate, Middle-earth Enterprises or any licensee. The app icon, wordmark and social preview do not use Tolkien artwork or logos.
- **Apple, iTunes, iPod, AirPlay, Mac, macOS, Finder, Safari and Apple Podcasts** are trademarks of Apple Inc. Glir is an independent project **inspired by** the classic iTunes look and workflow. It is not affiliated with, endorsed by or sponsored by Apple, and contains no Apple artwork or code. Glir's "Genius" feature is a local, offline similarity playlist that has no relation to Apple's feature of the same name (README and docs say "Genius-style"; the in-app name has not been changed).
- **Innioasis** and **Y2** are names and marks of their owner. Glir supports the file layout of the Innioasis Y2 player but is not affiliated with, endorsed by or sponsored by Innioasis.
- **Audible** and **Amazon** are trademarks of Amazon.com, Inc. or its affiliates. **Rockbox**, **FiiO**, **HiBy**, **MusicBrainz**, **AcoustID**, **Hardcover**, **Open Library** and other names belong to their owners and are used only to say what Glir works with.
- **Fonts and images.** The app icon (`branding/glir-icon.svg`, generated by `branding/make_icon.py`), wordmark and social preview were created for this project and are MIT-licensed with the rest of Glir. The wordmark is set in Cardo and its tagline in Fira Sans Light, both under the SIL Open Font License 1.1; only rendered images are distributed, not the font files. The app itself uses the macOS system fonts and symbols. The README screenshots show only generated demo data (see `docs/images/README.md`).
