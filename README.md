<p align="center"><img src="branding/social-preview.png" alt="Glir: a classic MP3 library for the Mac" width="720"></p>

# Glir

**A classic MP3 library for the Mac, in the spirit of iTunes before streaming.** Rip your CDs, fix your tags, keep your files organized, listen to audiobooks and podcasts, and sync to a real MP3 player. The first supported player is the **Innioasis Y2**.

*glîr* is Sindarin for "a song, a poem". Glir is MIT licensed, runs on Apple silicon and Intel Macs, has no account, no ads and no telemetry.

<p align="center"><img src="docs/images/library-list.png" alt="Glir library window with the song list" width="860"></p>

## Screenshots
All screenshots show generated demo data only (invented artists, synthesised audio, test-pattern covers); see [docs/images/README.md](docs/images/README.md).

| | |
|---|---|
| ![Album list view](docs/images/album-list.png) | ![Album grid view](docs/images/album-grid.png) |
| ![Audiobooks library](docs/images/audiobooks.png) | ![Device sync with an Innioasis Y2 profile](docs/images/device-y2.png) |
| ![Get Info for an audiobook with series and narrator](docs/images/get-info.png) | ![Look Up Audiobook sheet](docs/images/lookup-audiobook.png) |
| ![MiniPlayer](docs/images/mini-player.png) | ![Equalizer](docs/images/equalizer.png) |
| ![Visualizer](docs/images/visualizer.png) | ![Settings](docs/images/settings.png) |

## Contents
[Features](#features) · [Install](#install) · [Requirements](#requirements) · [Build from source](#build-from-source) · [Where things are stored](#where-things-are-stored) · [Privacy](#privacy) · [Keyboard shortcuts](#keyboard-shortcuts) · [Online lookup](#online-lookup) · [Devices](#innioasis-y2-profile) · [AppleScript](#applescript) · [Status](#status-and-known-limitations) · [Troubleshooting](#troubleshooting) · [How this was built](#how-this-was-built) · [License](#license) · [Acknowledgements](#acknowledgements-and-disclaimers)

## Features

### Playback
- **Library window:** brushed-metal window with a green "now playing" display and a sortable, striped track list; search, ratings, play counts, checkboxes, and playlists you can reorder by dragging. Smart playlists, folders, Up Next, and View Options.
- **Views (⌥⌘3 / ⌥⌘4 / ⌥⌘5):** a song list, an iTunes-style *Album List* (each album a section with its cover beside its songs), or a *Grid* of covers. All follow search and the selected playlist; covers are cached as thumbnails in `~/Music/Glir/Artwork Cache`.
- **MiniPlayer (⌥⌘M):** a compact strip with transport, volume and an LCD with a scrubber. *Show Artwork* puts the cover beside the text; type in its search field to find and play songs; the list button shows Up Next; the pin keeps it on top. It also controls internet radio: play/pause and volume work for the playing station, and Previous/Next are disabled while a station is playing.
- **Full screen and Now Playing:** ⌃⌘F for full screen; View ▸ Show Now Playing (⌥⌘F) is a full-screen artwork view.
- **Visualizer (⌘T):** pick one in View ▸ Visualizer. The *Glir Visualizer* (the default, drawn with Metal) has glowing cores that move with the music and throw out rays of light over a drifting nebula: M changes the mode (20 of them), P the palette, C turns on a new mode for each song, F freezes the particles while the camera circles them, L locks the camera, N turns the nebula on or off, A/S add or remove particles and +/− change the brightness. The *Glir Classic Visualizer* draws the music in one of 12 forms over a moving trail (12 effects) in 12 color schemes: Q/W, A/S and Z/X step through them, R picks a random combination, M switches between random, saved and frozen, Shift-0 to Shift-9 save a look and 0 to 9 bring it back, D resets, N gives high-contrast colors, C shows the current settings, F shows the frame rate and T caps it at 30 fps. *Spectrum Analyzer* shows a spectrum, a waveform or both (M or 1/2/3). In any visualizer, press ? for the keys: I shows song info (it also appears with the cover when the song changes), ←/→ change song, ↑/↓ change volume, Space plays or pauses, Esc closes it, and ⌃⌘F or a double-click goes full screen. It is fed from a tap on the engine output (installed only while the window is open). **Equalizer** with presets (⌥⌘E), loudness normalization options, gapless playback for MP3s that carry encoder-delay information, AirPlay speakers through the macOS output device list.
- **macOS integration:** Dock menu, optional song-change notifications and menu-bar item (both off by default; Settings ▸ Desktop), media keys, AppleScript.

### Library
- **Import:** drag in files or folders. Anything that isn't an MP3 (FLAC, AAC/M4A, WAV, AIFF, OGG, ...) is converted with LAME (V0 by default). Files are copied into `~/Music/Glir/Media/Artist/Album/NN Title.mp3`.
- **Get Info (⌘I):** edit one song or many at once (differing fields show "Mixed"). Tags are written into the file as ID3v2.3, the file is renamed to match, and other tag data (lyrics, ReplayGain, sort orders, ...) is preserved. Undo/Redo for edits, removals and playlists.
- **Housekeeping:** File ▸ Show Duplicates (⌥ for exact matches) with keep-the-best removal; missing files are marked "!" and can be located; an *Automatically Add to Glir* watch folder; playlist import/export (M3U, M3U8, PLS, text, iTunes XML); an iTunes-compatible `Glir Library.xml`; library backup/restore; choose, create or move the library folder in Settings ▸ Library (or hold Option at launch).
- **Genius-style playlists (local, no account):** right-click a song ▸ *Start Genius* (⌥⌘G) builds a playlist of the most similar songs in *your* library (shared genre, artist, era, tags, co-play history, ratings, and optional cached ListenBrainz similar-artist hints), plus automatic *Genius Mixes* by genre and decade. Despite the menu name, this is Glir's own offline feature and has nothing to do with Apple's.

### Ripping and import from CD
- Identifies the disc by its MusicBrainz Disc ID, lets you choose an edition, shows editable names and the cover, then imports. A CD can be shown, offered for import, or imported automatically when inserted. Rips can be compared with the AccurateRip database (on by default; skipped quietly when offline). Burning a playlist to disc is available through macOS's disc burner.

### Tagging and lookup
- **Look Up Online (⌘L):** finds the album on MusicBrainz and shows the changes before applying them. Track numbers, lengths and fuzzy titles are used, so rips named "Track 01" still match.
- **Get Album Artwork:** Cover Art Archive covers, confident matches only.
- **Identify by Sound (⇧⌘L):** Chromaprint fingerprints identified on AcoustID, grouped into albums; works when tags are missing. Needs your own free AcoustID application key.
- **Look Up Audiobook...:** title, author, narrator, series, year, description and cover from Audible/Audnexus, Open Library and (with your key) Hardcover, with a per-field preview. See [Online lookup](#online-lookup).

### Devices and audiobooks
- **Audiobooks:** a separate library. Add them with File ▸ Add Audiobooks..., by dropping files on *Audiobooks*, or with *Mark as Audiobook*. M4B/M4A files are kept as they are, chapters intact. Playback remembers your place; Controls ▸ Spoken Word Speed sets 0.75x to 2x. Chapter lists (Nero `chpl` or QuickTime chapter tracks) skip chapters with Next/Previous. DRM-protected books (Audible AAX/AAXC, FairPlay) are refused, not converted.
- **Device sync:** automatic or manual; whole library, selected playlists/artists/albums/genres, or nothing; audiobooks separately. Drag songs onto the device, capacity bar, safe eject. *Convert on sync* to 128/192/256 kbps (cache keeps library files untouched), *Autofill* the remaining space, and *Sync All Devices*. Presets for **Innioasis Y2**, **Rockbox**, generic USB/SD, and FiiO/HiBy; Glir only ever changes files it put on the device and strips macOS `._` junk.
- Details for the Y2 layout, audiobook formats, combining multi-part books and adopting books already on a player are in [Innioasis Y2 profile](#innioasis-y2-profile) and [Audiobooks on devices](#audiobooks-on-devices).

### Podcasts and radio
- **Podcasts:** subscribe by feed address or search Apple's free podcast directory (lookup only); per-show refresh/download/delete rules, resume where you stopped, OPML import/export, optional device sync of unplayed episodes.
- **Internet radio:** favorites, the radio-browser.info directory, custom streams (direct, PLS, M3U), ICY song titles.

### Sharing (off by default)
- Share your library (or selected playlists) with other Glirs on your local network (Bonjour `_glir._tcp`, HTTP with byte-range streaming, optional password, local peers only), and browse/stream/copy from theirs. An optional *web remote* gives a phone page with transport, volume and search. Interoperability with iTunes/DAAP clients is **not** implemented.

## Install
Download `Glir-<version>.dmg` from the [Releases](https://github.com/creedofman/glir/releases) page, open it, and drag **Glir** onto **Applications**. Releases are universal (Apple silicon and Intel). Signed and notarized releases open normally. A release marked **UNSIGNED** (or a build you made yourself) is ad-hoc signed and not notarized: right-click the app, choose Open, and confirm the first time (or System Settings ▸ Privacy & Security ▸ Open Anyway). Each release also carries `glir-third-party-sources-<version>.tar.gz`, the source for the bundled GPL/LGPL tools. Maintainers: see [docs/RELEASING.md](docs/RELEASING.md).

ffmpeg, ffprobe and fpcalc are bundled in releases; nothing else needs installing.

### Bundled third-party software and licensing
Glir's own code is MIT. Releases bundle static builds of `ffmpeg` and `ffprobe` (third-party builds, GNU **GPL v3** because they include GPL components such as LAME and x264) and Chromaprint's `fpcalc` (**LGPL 2.1**). Glir runs them only as separate programs. Licence texts are in [`licenses/`](licenses/) (also inside the app and DMG), and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) says exactly what is bundled, where it comes from, and how to obtain the corresponding source.

## Requirements
- macOS 14 (Sonoma) or later, Apple silicon or Intel (developed on macOS 26 on an Intel Mac; Apple silicon builds come from the universal release)
- To build from source: Xcode 16 or later (Swift 6 toolchain)
- ffmpeg for conversion and CD ripping: bundled in releases; when building from source use `scripts/fetch-ffmpeg.sh` or `brew install ffmpeg`
- Optional: an [AcoustID application key](https://acoustid.org/new-application) for Identify by Sound; a [Hardcover](https://hardcover.app) API key for Hardcover lookups

## Build from source
```bash
git clone https://github.com/creedofman/glir.git && cd glir
scripts/fetch-ffmpeg.sh        # optional: pinned static ffmpeg/ffprobe (universal) into vendor/ (GPL builds, see licensing above)
scripts/fetch-fpcalc.sh        # optional: Chromaprint's fpcalc into vendor/
scripts/build-app.sh release   # -> build/Glir.app  (add --universal for arm64 + x86_64)
scripts/make-dmg.sh            # -> dist/Glir-<version>.dmg
open build/Glir.app
swift test                     # unit tests
```
The build is ad-hoc signed for running on your own Mac. Without the fetch scripts, Glir uses Homebrew's `ffmpeg` and `chromaprint` if installed. Contributing: [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md).

## Where things are stored
| What | Where |
|---|---|
| Music files | `~/Music/Glir/Media/` |
| Audiobooks | `~/Music/Glir/Media/Audiobooks/Author/Book/Book.ext` (series: `Author/Series/N - Title/N - Title.ext`) |
| Podcast episodes | `~/Music/Glir/Media/Podcasts/Show/` |
| Library database | `~/Music/Glir/Glir Library.sqlite` |
| Per-device sync settings | `~/Music/Glir/Devices/<device-id>.json` |
| On each device | `/.glir/device.json` (identity), `/.glir/manifest.json` (every file Glir put there), `/.metadata_never_index` |
| Settings | macOS preferences domain `local.user.glir` |
| Secrets (sharing password / web PIN, AcoustID and Hardcover keys) | macOS Keychain, service `local.user.glir` |

(The `local.user` prefix is the default bundle identifier; builds from your own fork can set `GLIR_BUNDLE_ID`.)

### Library location
Glir creates `~/Music/Glir` on first run. To keep the library somewhere else (for example an external drive), use **Settings ▸ Library**: it shows the current folder, with *Show in Finder*, *Choose Library…* (an existing library, or an empty folder to start a new one), *Create New Library…*, *Use Default Library* (only when a custom folder is set) and *Move Library…*. Move copies the whole library to an empty folder after checking free space, verifies the copy, and only then asks whether to put the original in the Trash; a failed or cancelled move leaves the original untouched and removes the partial copy. After any change Glir offers to relaunch. Holding Option while Glir starts offers the same choices before the library opens. If the chosen folder is missing at launch (drive not connected), Glir asks whether to use the default library, choose another, or quit, rather than creating a new empty library there. The setting is disabled when `GLIR_LIBRARY_ROOT` is set.

## Privacy
- **No telemetry, analytics, accounts or ads.** Glir does not phone home and has no auto-update check.
- **The network is used only** for things you start or enable: MusicBrainz / Cover Art Archive / AcoustID lookups, audiobook lookups (Audible catalog, Audnexus, Open Library, Hardcover), podcast feeds and downloads, internet radio, optional ListenBrainz similar-artist hints (Controls ▸ Genius Uses Online Hints), AccurateRip checks while ripping, and library sharing on your local network (off by default).
- Lookups send search terms (titles, artists, disc IDs, fingerprints) to those services, not your files. Nothing is sent until you click Look Up or switch the feature on.
- Passwords and API keys are kept only in the macOS Keychain.
- "Play counts back" reads Rockbox's `.scrobbler.log` from your own device; Glir does not upload scrobbles anywhere.

## Keyboard shortcuts
Shortcuts are shown in the menus. Highlights: Get Info ⌘I, Look Up Online ⌘L, Identify by Sound ⇧⌘L, MiniPlayer ⌥⌘M, Visualizer ⌘T, Equalizer ⌥⌘E, Start Genius ⌥⌘G, Now Playing ⌥⌘F, full screen ⌃⌘F, views ⌥⌘3/4/5, Sync All Devices ⌥⇧⌘S, Next/Previous Chapter ⌥⌘→/←, Chapters... ⌥⌘C. Media keys control playback.

## Online lookup

*Look Up Audiobook...* (Get Info button, Advanced menu, and the right-click menu on audiobooks) fills in audiobook details from online catalogs. Nothing is sent until you click **Look Up**.

> **Unofficial services.** Audible's catalog search and Audnexus are unofficial, community or undocumented interfaces. Glir has no affiliation with Audible, Amazon or Audnexus, and they may change or stop working at any time. You are responsible for using them in line with their terms. Glir sends at most one request per second per provider.

- **Sources, in order:** Audible's public catalog search with [Audnexus](https://api.audnex.us) for detail by ASIN; Hardcover (only when you have saved a key); [Open Library](https://openlibrary.org). Results for the same book are merged and ranked by title/author similarity. A provider that fails or times out (10 s) is reported in the status line and doesn't stop the others. The User-Agent is `Glir/1.0 (contact via github.com/creedofman/glir)`.
- **Review before applying:** pick a result to see a Current / From lookup table with a checkbox per field (title, author, narrator, series, series part, year, description, cover). *Apply* is one Undo step. The file is only moved to match its new tags if you tick *Update file location*.
- **Several books:** *Auto-Match All* applies the top result only when its title is at least 85% similar and the author matches; everything else is queued for you.
- **Narrator** is stored per song in the library and written into MP3 files as ID3 `TXXX NARRATOR`; for M4B/M4A it stays in the library only. Series is stored as `GLIR_SERIES` / `GLIR_SERIES_PART` (MP3) or Grouping `Series #N` (MP4).
- **Hardcover key (optional):** Settings ▸ Lookup. It is stored **only in the macOS Keychain** and never shown again; errors are masked. Use of the Hardcover API is subject to Hardcover's terms and attribution requirements. For development, `GLIR_HARDCOVER_KEY` is read from the environment and never written anywhere.
- **Keeping secrets out of git:** `.gitignore` covers `.env`, `*.key`, `*.secret`, `*.p12`, `*.p8`, `*.pem`; the test `NoSecretsInRepoTests` scans sources, tests, scripts and docs for tokens; `scripts/install-git-hooks.sh` installs a pre-commit hook that runs the same checks.
- **Tests and demos never use the network:** providers talk through an `HTTPFetching` protocol; `GLIR_LOOKUP_STUB=<folder>` runs the app against canned answers (`scripts/make-book-lookup-stub.sh`).

Data sources: MusicBrainz (core data CC0), Cover Art Archive, AcoustID, Open Library, Hardcover; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for terms and attribution.

## Innioasis Y2 profile
`Music/<Artist>/<Album>/NN Title.mp3`, ID3v2.3 tags, embedded art shrunk to a 500 px baseline JPEG, and playlists at `Music/<Name>.m3u` (extended M3U with paths relative to `Music/`). Audiobooks have their own layout and format rules, see [Audiobooks on devices](#audiobooks-on-devices). To support another player, add a `DeviceProfile` in `Sources/GlirCore/DeviceSync.swift`; `scripts/y2-testkit.sh` writes a test set for checking a new player. *Innioasis* and *Y2* belong to their owner; Glir is not affiliated with them.

Optional **Play counts back** reads Rockbox's `.scrobbler.log` and only does something when the player runs Rockbox with its scrobbler enabled; Innioasis documents no play-count log for the stock Y2 firmware.

## Audiobooks on devices
Per [Innioasis's audiobook guide](https://www.innioasis.com/a/docs/y2/audiobook-app), the Y2's Audiobook app only treats files inside a top-level folder named exactly `Audiobooks` as books (resume and speed work only there), and it can't read DRM-protected M4B/AAX.

| Book | Device path |
|---|---|
| Single file | `Audiobooks/<Author>/<Book>/<Book>.m4a` |
| Series volume | `Audiobooks/<Author>/<Series>/<N - Title>/<N - Title>.m4a` |
| Several files, not combined | `Audiobooks/<Author>/<Book>/NN Part.m4a` |
| Flat option (device page) | `Audiobooks/<Author> - <Book>/...` |

- **Cover:** a `cover.jpg` (JPEG, at most 600 px) is written beside each book; Glir owns it. An existing `cover.jpg` that Glir didn't write is never replaced.
- **Format:** device files are M4A (AAC) with chapters. Non-protected AAC in an MP4 container is copied bit-for-bit and named `.m4a`; everything else (MP3 parts, FLAC, OGG, WAV, ALAC...) is converted to AAC at 64, 96 or 128 kbps. Library originals are never changed.
- **Combine multi-part books:** two or more files become one M4A with one chapter per file (on by default, per-device override).
- **DRM:** Audible AAX/AAXC, FairPlay M4P and DRM'd M4B/M4A are refused at import with a message and are never copied to a device.
- **Adopt Existing Audiobooks...** (device page): scans a drive that already has books read-only and matches them to library books, so they aren't copied again.
- **Cleanup and safety:** each sync removes `.DS_Store`, `._*`, `Thumbs.db`, `desktop.ini` and Glir's own temp files inside the managed folders. Glir never deletes or overwrites any other file it didn't write.

## Project layout
| Path | Contents |
|---|---|
| `Sources/GlirCore` | No UI: models, SQLite (GRDB), ID3 reader/writer, importer/encoder, editor, device sync, MusicBrainz, CD TOC / Disc ID, AcoustID |
| `Sources/Glir` | AppKit app: windows, controls, player, device/CD pages, lookup, settings |
| `Tests/GlirCoreTests` | Unit tests, with MusicBrainz response fixtures |
| `scripts/` | Build, fetch tools, make-dmg, notarize, dev harness, demo-data generators, screenshots |
| `branding/` | Icon source and generator, icon set, wordmark, social preview (see `branding/README.md`) |
| `licenses/` | Full licence texts for Glir and its third-party components |
| `docs/` | Releasing, contributing, screenshots |

### Development harness
`GLIR_LIBRARY_ROOT=/tmp/x` runs against a throwaway library. In that mode real devices are ignored, except one named with `GLIR_DEMO_DEVICE`. Other hooks: `GLIR_IMPORT`, `GLIR_PLAY`, `GLIR_SNAPSHOT` (window-only PNG), `GLIR_DEMO_DIR`, `GLIR_DEMO_CD` (with `scripts/make-fake-cd.sh`), `GLIR_DEMO_LOOKUP`, `GLIR_DEMO_BOOKLOOKUP` (with `GLIR_LOOKUP_STUB`), `GLIR_DEMO_INFO`, `GLIR_DEMO_ALBUMS` (with `scripts/make-demo-audiobooks.sh`), `GLIR_DEMO_PODCASTS`, `GLIR_DEMO_M9` (Genius tour), `GLIR_DEMO_AB`, `GLIR_DEMO_MINI`, `GLIR_DEMO_SCRIPT=<file.applescript>`, `GLIR_DEMO_SETTINGS_LIBRARY=1` with `GLIR_DEMO_SNAPSHOT=<png>` (Settings ▸ Library with a made-up path). `scripts/make-screenshots.sh` regenerates `docs/images/` from demo data. To test a throwaway copy without touching `build/Glir.app`: `GLIR_APP_OUT=/tmp/x/Glir.app GLIR_BUNDLE_ID=local.user.glir.test scripts/build-app.sh release`.

## AppleScript
Glir ships a scripting dictionary (`Resources/Glir.sdef`):
```applescript
tell application "Glir"
    player state                       -- stopped / playing / paused
    name of current track & " by " & artist of current track
    set sound volume to 60             -- 0-100
    set player position to 30
    set rating of current track to 80  -- 0-100, 20 per star
    play track "Blue Room"
    play playlist "Road Trip"
    set hits to search tracks for "ezra cole"
    playpause / pause / stop / next track / previous track
    count of tracks, name of every playlist
end tell
```
The first time another app (Terminal, Script Editor) controls Glir, macOS asks for Automation permission. Not included: App Intents / Shortcuts actions and a Notification Center widget (both need Xcode metadata or signed extensions that a Swift Package build cannot produce).

## Status and known limitations
Glir follows a milestone plan modelled on iTunes 12.1.2 (the last version with local-library features such as Genius, sharing and device sync). **Milestones M1 to M9 are implemented**, covering playback, library, import/ripping, tagging and lookup, devices, audiobooks, podcasts, radio, sharing and Genius-style playlists. It is a young project mostly exercised by one person. Known gaps, stated plainly:

- **Not tested on real hardware:** AirPlay output, disc burning, and library sharing between two real Macs on a LAN have only been checked in code and in simulation/loopback.
- **Y2 chapter skipping is unverified:** Glir writes chapters into M4A files, but whether the Y2's own firmware skips them has not been confirmed. The Y2 is the primary target; the Rockbox, generic and FiiO/HiBy presets have had less testing.
- **Gapless playback and AccurateRip checks** are implemented but have mostly been exercised with generated material, not a large collection of real discs.
- **Rockbox play counts** only work if the player writes a `.scrobbler.log`.
- **Not implemented:** DAAP/iTunes-client sharing, App Intents/Shortcuts, a widget, and App Store distribution (needs the sandbox).
- Audiobook lookups depend on **unofficial** services that can change or break without notice.
- The in-app *Genius* name is kept for now; it is a local similarity feature and not Apple's.
- English UI only. VoiceOver and other accessibility features have not been audited.

Ideas and bug reports are welcome; see [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md).

## Troubleshooting
- **"Glir can't be opened because Apple cannot check it":** you have an unsigned/ad-hoc build. Right-click the app ▸ Open, or System Settings ▸ Privacy & Security ▸ Open Anyway.
- **Conversion or ripping does nothing:** ffmpeg is missing. Use a release build, run `scripts/fetch-ffmpeg.sh`, or `brew install ffmpeg`. *Identify by Sound* also needs `fpcalc` and your AcoustID key (Settings).
- **Device not shown:** it must be a mounted volume (FAT32/exFAT). Glir ignores real devices when started with `GLIR_LIBRARY_ROOT`. Use File ▸ Eject in Glir before unplugging.
- **A song shows "!":** its file moved; select it and use Locate.
- **Lookup finds nothing:** check your connection, the status line for the provider that failed, and your Hardcover/AcoustID key in Settings. Audiobook providers are unofficial and may be down.
- **Sharing can't be found:** both Macs must be on the same network; allow incoming connections when macOS asks and check System Settings ▸ Privacy & Security ▸ Local Network.
- **Start over / use another library:** hold Option while launching, or move `~/Music/Glir` aside.

## How this was built
Glir was **designed and developed with Claude (Anthropic) working as an AI coding assistant**, in Claude Code sessions directed by the maintainer. The maintainer decides what to build, reviews the changes, runs the tests and releases, and owns the project and its licence; the assistant wrote much of the code, tests and documentation under that direction. Commits made in those sessions carry a `Co-Authored-By: Claude ...` trailer. Contributors are welcome to use AI tools too, if they say so in the pull request and take responsibility for the result (see [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md)).

## License
MIT. See [`LICENSE`](LICENSE) (copyright the maintainer, Alex / creedofman). Bundled and linked third-party components keep their own licences: [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and [`licenses/`](licenses/). Security issues: [SECURITY.md](SECURITY.md). Community standards: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Acknowledgements and disclaimers
- Data and services: [MusicBrainz](https://musicbrainz.org) (core data CC0; please consider supporting it), [Cover Art Archive](https://coverartarchive.org), [AcoustID](https://acoustid.org) and [Chromaprint](https://github.com/acoustid/chromaprint), [Open Library](https://openlibrary.org), [Hardcover](https://hardcover.app), [radio-browser.info](https://www.radio-browser.info), [ListenBrainz](https://listenbrainz.org), AccurateRip. Software: [FFmpeg](https://ffmpeg.org), [LAME](https://lame.sourceforge.io), [GRDB.swift](https://github.com/groue/GRDB.swift).
- **Unofficial lookups:** Audible and Audnexus are used through unofficial interfaces; Glir is not affiliated with or endorsed by Audible, Amazon or Audnexus. Audible and Amazon are trademarks of Amazon.com, Inc. or its affiliates. Using these interfaces is your responsibility under their terms.
- **Apple:** Glir is inspired by iTunes but is an independent project, not affiliated with, endorsed by or sponsored by Apple Inc., and uses no Apple artwork or code. Apple, iTunes, iPod, AirPlay, Mac and macOS are trademarks of Apple Inc. Glir's Genius-style playlists are a local feature unrelated to Apple's Genius.
- **Innioasis:** Glir is not affiliated with Innioasis. *Innioasis* and *Y2* are names of their owner and are used only to say which player Glir supports.
- **Glir** is a Sindarin word from J.R.R. Tolkien's languages; Glir is not affiliated with the Tolkien Estate or Middle-earth Enterprises. The app icon and wordmark were created for this project and use no Tolkien artwork.
- Everything in `docs/images/` is generated demo data.
