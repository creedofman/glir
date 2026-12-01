<p align="center"><img src="branding/social-preview.png" alt="Glir — a classic MP3 library for the Mac" width="720"></p>

# Glir

**A classic MP3 library for the Mac, in the spirit of iTunes before streaming.** Rip your CDs, fix your tags, keep your files organized, and sync to a real MP3 player. The first supported player is the **Innioasis Y2**.

*glîr* is Sindarin for "a song, a poem".

<p align="center"><img src="docs/screenshots/library.png" alt="Glir library window" width="860"></p>

## Features
- **MiniPlayer (⌥⌘M):** a compact brushed-metal strip with transport, volume, and an LCD with a scrubber. *Show Artwork* puts the cover beside the text; type in its search field to find and play songs; the list button shows Up Next; the pin keeps it above other windows (View menu too). It remembers where you put it, and the main window comes back when you leave it.
- **Full screen and Now Playing:** the main window goes full screen (⌃⌘F). View ▸ Show Now Playing (⌥⌘F) is a full-screen artwork view with title, artist, album, scrubber and transport; Esc or a click leaves it.
- **Visualizer (⌘T):** spectrum, waveform or both, fed from a tap on the engine output (only installed while the window is open). Keys 1/2/3 switch style, F goes full screen.
- **macOS integration:** a Dock menu (now playing, Play/Pause, Next, Previous, rating, Show Up Next); optional song-change notifications with the cover and an optional menu-bar item (both off by default, in Settings ▸ Desktop); AppleScript support (see below).
- **Sharing (Settings ▸ Sharing, off by default):** share the library (or selected playlists) on your local network, advertised with Bonjour (`_glir._tcp`) and served over HTTP with byte-range streaming of the original files, optional password, local-network peers only. Other Glirs list it under SHARED (File ▸ Connect to Shared Library… takes an address), browse it with the normal views, stream by playing (a temporary copy is downloaded) and *Copy to Library* (menu or drag). Optional *web remote* (also off): a phone page with transport, volume, search, Up Next and cover, protected by the password/PIN, with URL and QR code in Settings. macOS asks once whether Glir may accept incoming connections. DAAP/iTunes-client compatibility is not implemented.
- **Internet radio:** RADIO in the sidebar: favorites, and the radio-browser.info directory (name/tag/country search, top clicked), custom streams (direct, PLS, M3U), ICY song titles in the display. `scripts/fake-icecast.py` is a localhost test station.
- **Genius (local, no account):** right-click a song ▸ *Start Genius* (⌥⌘G) builds a "Genius" playlist of 25/50/75/100 library songs most similar to it (shared genre, artist, album artist, era, Grouping/Comment tags, co-play from your play history, ratings, and optional cached ListenBrainz similar-artist hints), seed first, with Refresh and Save as Playlist. GENIUS in the sidebar also lists automatic *Genius Mixes* by genre and decade ("Rock 90s Mix"), each playable or shuffled, with Regenerate. View ▸ Show Genius Sidebar (⌃⌘G) shows a Related panel for the playing song (click plays, drag to a playlist). Online hints (MusicBrainz id lookup, 1 request/second, cached 60 days) can be switched off under Controls ▸ Genius Uses Online Hints and are skipped silently when offline.
- **Library:** brushed-metal window with a green "now playing" display and a sortable, striped track list. Includes search, ratings, play counts, checkboxes, and playlists you can reorder by dragging.
- **Views (⌥⌘3 / ⌥⌘4 / ⌥⌘5):** a song list, an iTunes-style *Album List* (each album is a section with its cover beside its songs), or a *Grid* of covers. All three follow search and the selected playlist; covers are cached as thumbnails in `~/Music/Glir/Artwork Cache`.
- **M4B chapters:** the chapter list (Nero `chpl` atom, or QuickTime chapter tracks via ffprobe) is read when an M4B/M4A plays. Next/Previous (buttons, MiniPlayer, Now Playing, media keys) skip chapters instead of files; Controls ▸ Next/Previous Chapter (⌥⌘→/←) and Chapters… (⌥⌘C) open a clickable list; the LCD shows the chapter title. The position is remembered by the audiobook bookmark.
- **Audiobooks:** a separate *Audiobooks* library. Add them with File ▸ Add Audiobooks…, by dropping files on *Audiobooks*, or with *Mark as Audiobook*. M4B/M4A files are kept as they are (chapters intact); `.m4b` files and anything tagged *Audiobook* / *Spoken Word* are detected automatically. Playback remembers your place, and Controls ▸ Spoken Word Speed sets 0.75×–2× (audiobooks and podcasts).
- **Podcasts:** a *Podcasts* page under LIBRARY. Subscribe… takes a feed address (`https://`, `feed://`, `itpc://`) or searches Apple's free podcast directory (lookup only). Per show: refresh every hour/day/week/manually (a background timer checks while Glir runs; conditional GET with ETag/Last-Modified, permanent redirects followed), download the newest N / all unplayed / manually, delete after played / a week after, episode order. Episodes download to `Media/Podcasts/<Show>/` and play as tracks that resume where you stopped and count as played at 95%; Play Next / Up Next work. Unplayed filter, OPML import/export. Device sync: all unplayed / selected shows / none, into a configurable folder (default `Podcasts`, may be nested such as `Audiobooks/Podcasts`); only unplayed downloaded episodes go on, played ones are removed at the next sync.
- **Import:** drag in files or folders. Anything that isn't an MP3 (FLAC, AAC/M4A, WAV, AIFF, OGG, …) is converted with LAME (V0 by default). Files are copied into `~/Music/Glir/Media/Artist/Album/NN Title.mp3`.
- **Get Info (⌘I):** edit one song or many at once (fields that differ show as "Mixed"). Tags are written into the file as ID3v2.3, the file is renamed to match, and other tag data (lyrics, ReplayGain, sort orders, …) is preserved.
- **Look Up Online (⌘L):** finds the album on MusicBrainz and shows the changes before applying them. Matching uses track numbers, song lengths and fuzzy titles, so rips named "Track 01" still match.
- **Get Album Artwork:** fetches covers from the Cover Art Archive, using confident matches only.
- **Identify by Sound (⇧⌘L):** fingerprints files with Chromaprint, identifies them on AcoustID, and groups them into albums. Works even when tags are missing.
- **CD ripping:** identifies the disc by its MusicBrainz Disc ID, lets you choose an edition, shows editable names and the cover, then imports. A CD can be shown, offered for import, or imported automatically when inserted.
- **Housekeeping:** File ▸ Show Duplicates (⌥ for exact matches) with keep-the-best removal; missing files are marked "!" and can be located (siblings in the same old folder are fixed too); an *Automatically Add to Glir* watch folder; Undo/Redo for edits, removals and playlists; playlist import/export (M3U, M3U8, PLS, text, iTunes XML); an iTunes-compatible `Glir Library.xml`; library backup/restore; hold Option at launch to choose another library.
- **Device sync:**
  - Automatic or manual; the whole library, selected playlists/artists/albums/genres, or nothing.
  - Audiobooks separately: all, selected books, or none.
  - Drag songs onto the device; capacity bar; safe eject; rename the device.
  - **Convert on sync:** per device, "Convert higher bit rate songs to 128/192/256 kbps MP3" (off by default). Conversions are cached in `~/Music/Glir/Sync Cache` (keyed by song, modification time and rate); plan and capacity numbers use the converted size. Library files are never changed.
  - **Autofill:** per device, fill the remaining space with random / highest rated / least played / most recently added songs, keeping a chosen amount free. The Autofill button replaces the previous fill; optionally it also tops up on every automatic sync. Autofilled songs are flagged in the device manifest, so they are the first to be replaced.
  - **Play counts back:** optional per device. Reads Rockbox's `.scrobbler.log` (`#AUDIOSCROBBLER/1.1`; listened entries only) and adds the plays to the library. Innioasis documents no play-count or scrobble log for the stock Y2 firmware, so this only does anything when the player runs Rockbox with its scrobbler enabled.
  - **Players:** presets for Innioasis Y2, Rockbox (FLAC/OGG/Opus/M4A, `.m3u8` in `/Playlists`), generic USB/SD card (MP3, `.m3u`) and FiiO/HiBy (MP3/FLAC/M4A); the profile name is editable per device.
  - **Several devices:** *File ▸ Sync All Devices* (⌥⇧⌘S) queues every set-up device and syncs them one after another with a combined progress bar; automatic syncs of devices that connect together queue the same way.
  - Glir only ever changes files it put on the device itself.
  - It strips macOS's hidden `._` files and won't silently overwrite a device that another library synced.

| | |
|---|---|
| ![Album List view](docs/screenshots/album-list.png) | ![Grid view](docs/screenshots/grid.png) |
| ![Audiobooks](docs/screenshots/audiobooks.png) | ![Device sync with audiobooks](docs/screenshots/device-audiobooks.png) |
| ![Look Up Online](docs/screenshots/lookup.png) | ![Device sync](docs/screenshots/device.png) |
| ![Get Info](docs/screenshots/info.png) | ![CD import](docs/screenshots/cd.png) |

## Requirements
- macOS 14 or later (developed on macOS 26, Intel)
- Xcode 16 or later / Swift 6 toolchain
- [Homebrew](https://brew.sh) `ffmpeg` (`brew install ffmpeg`), for conversion and CD ripping
- Optional: an [AcoustID application key](https://acoustid.org/new-application) for Identify by Sound

## Build
```bash
git clone https://github.com/creedofman/glir.git && cd glir
scripts/fetch-fpcalc.sh        # optional: downloads Chromaprint's fpcalc (LGPL) into vendor/
scripts/build-app.sh release   # → build/Glir.app
open build/Glir.app
swift test                     # unit tests
```
The build is ad-hoc signed for running on your own Mac.

## How things are stored
| What | Where |
|---|---|
| Music files | `~/Music/Glir/Media/` |
| Audiobooks | `~/Music/Glir/Media/Audiobooks/Author/Book/` |
| Podcast episodes | `~/Music/Glir/Media/Podcasts/Show/` |
| Library database | `~/Music/Glir/Glir Library.sqlite` |
| Per-device sync settings | `~/Music/Glir/Devices/<device-id>.json` |
| On each device | `/.glir/device.json` (identity), `/.glir/manifest.json` (every file Glir put there), `/.metadata_never_index` |
| Settings | macOS preferences domain `local.alex.glir` |
| Secrets (sharing password / web PIN, AcoustID key) | macOS Keychain, service `local.alex.glir` (older values are moved there from preferences on first launch) |

Glir was briefly called *Crate*. On first launch it moves `~/Music/Crate` to `~/Music/Glir`, carries over its settings, and renames a device's `.crate` folder to `.glir` the next time it syncs.

## Innioasis Y2 profile
`Music/<Artist>/<Album>/NN Title.mp3`, ID3v2.3 tags, embedded art shrunk to a 500 px baseline JPEG, and playlists at `Music/<Name>.m3u` (extended M3U with paths relative to `Music/`).
Audiobooks go to `Audiobooks/<Author>/<Book>/NN Part.ext` (or `Audiobooks/<Author> - <Book>/`, chosen on the device page). Per [Innioasis's audiobook guide](https://www.innioasis.com/a/docs/y2/audiobook-app), the Y2's Audiobook app only treats files inside a top-level folder named exactly `Audiobooks` as books (resume and speed work only there). It doesn't play DRM-protected M4B/AAX, so Glir copies M4B/M4A untouched and re-tags MP3s like music.
To support another player, add a `DeviceProfile` in `Sources/GlirCore/DeviceSync.swift`.
`scripts/y2-testkit.sh` writes a test set (art sizes, tag versions, sorting, playlist path styles) for checking a new player.

## Project layout
| Path | Contents |
|---|---|
| `Sources/GlirCore` | No UI: models, SQLite (GRDB), ID3 reader/writer, importer/encoder, editor, device sync, MusicBrainz, CD TOC / Disc ID, AcoustID |
| `Sources/Glir` | AppKit app: windows, controls, player, device/CD pages, lookup, settings |
| `Tests/GlirCoreTests` | Unit tests, with MusicBrainz response fixtures |
| `scripts/` | Build, fetch-fpcalc, dev harness, test-data generators |
| `branding/` | Icon source, icon set, wordmark, social preview (see `branding/README.md`) |

### Development harness
`GLIR_LIBRARY_ROOT=/tmp/x` runs against a throwaway library. In that mode real devices are ignored, except one named with `GLIR_DEMO_DEVICE`.
Other hooks: `GLIR_IMPORT`, `GLIR_PLAY`, `GLIR_SNAPSHOT`, `GLIR_DEMO_DIR`, `GLIR_DEMO_CD` (use with `scripts/make-fake-cd.sh`), `GLIR_DEMO_LOOKUP`, `GLIR_DEMO_INFO`, `GLIR_DEMO_ALBUMS` (album views + audiobooks; use with `scripts/make-demo-audiobooks.sh`), `GLIR_DEMO_PODCASTS=<feed url>` (podcast tour; use with `scripts/make-demo-podcast.sh`), `GLIR_DEMO_M9` (Genius tour; use with `scripts/make-genius-demo.sh`), `GLIR_DEMO_MINI` (MiniPlayer / Now Playing / visualizer snapshots), `GLIR_DEMO_SCRIPT=<file.applescript>` (runs a script against the instance itself, no Automation prompt). To test a throwaway copy without touching `build/Glir.app`: `GLIR_APP_OUT=/tmp/x/Glir.app GLIR_BUNDLE_ID=local.alex.glir.test scripts/build-app.sh release`.

## AppleScript
Glir ships a scripting dictionary (`Resources/Glir.sdef`, bundled by `scripts/build-app.sh`):
```applescript
tell application "Glir"
    player state                       -- stopped / playing / paused
    name of current track & " — " & artist of current track
    set sound volume to 60             -- 0-100
    set player position to 30
    set rating of current track to 80  -- 0-100, 20 per star
    play track "Blue Room"
    play playlist "Road Trip"
    set hits to search tracks for "ezra cole"   -- list of tracks
    playpause / pause / stop / next track / previous track
    count of tracks, name of every playlist
end tell
```
The first time another app (Terminal, Script Editor) controls Glir, macOS asks for Automation permission.
Not included: App Intents / Shortcuts actions (they need Xcode's App Intents metadata step, which a Swift Package build doesn't run) and a Notification Center widget (WidgetKit needs an app-extension bundle signed with a developer identity and an app group; ad-hoc builds can't load one). The optional menu-bar item stands in for the widget.

## Roadmap
- Gapless playback
- Verified CD rips (AccurateRip)

## License
MIT. See [`LICENSE`](LICENSE). Third-party components, data and services are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
Glir is an independent project, not affiliated with Apple, Innioasis, or the Tolkien Estate.
