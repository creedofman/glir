# Changelog

All notable changes to Glir are listed here, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/) (while below 1.0, minor versions may change behaviour).

Release notes on GitHub are generated from the section for that version. To add notes for a new
release, put them under `## [Unreleased]` and rename the heading when you tag.

## [Unreleased]

## [0.2.0] - 2026-12-11

Visualizers with the controls of iTunes 12.1.2.

### ✨ Added
- **Glir Visualizer**, a Metal particle visualizer modelled on the controls of iTunes 12.1's main visualizer: glowing cores and rays of light that follow the music, 20 modes (M), 8 palettes (P), auto-cycle per song (C), freeze with a slowly circling camera (F), camera lock (L), nebula (N), particle count (A/S) and brightness (+/−). It is now the default visualizer; Macs without Metal get the classic one.
- **Glir Classic Visualizer**, modelled on the controls of iTunes 12.1's classic visualizer: 12 forms, 12 effects and 12 color schemes (Q/W, A/S, Z/X), random configurations (R), random, saved-slideshow and freeze modes (M), ten saved configurations (Shift-0 to Shift-9 to save, 0 to 9 to show, D to reset), high-contrast colors (N), configuration info (C), and a frame-rate display (F) and 30 fps cap (T).
- **View ▸ Visualizer** submenu for choosing between the Glir Visualizer, the Glir Classic Visualizer and the Spectrum Analyzer.
- Visualizer keys as in iTunes: ? or H for help, I for song info, ←/→ for previous/next song, ↑/↓ for volume, Esc to close.
- The song title, artist, album and cover appear in the visualizer for a few seconds when the song changes.

### 🔧 Changed
- In the visualizer, F no longer toggles full screen (use ⌃⌘F or double-click), and M cycles the spectrum styles.
- Release builds fall back to the ffmpeg shipped in 0.1.5 (verified by checksum) when the upstream download site is unavailable.

## [0.1.5] - 2026-12-02

Maintenance release. There are no changes to the app itself.

### 🔧 Changed
- Release builds now run in a protected GitHub environment that needs maintainer approval, with signing keys stored as environment secrets.
- Release notes are generated from this changelog.

## [0.1.4] - 2026-12-02

First public release: a Mac music and audiobook player and library manager in the spirit of classic iTunes,
with first-class support for the Innioasis Y2 player.

### ✨ Highlights
- **Audiobooks done properly.** Books sync to the Y2 as M4A with chapters in the folder layout the player expects
  (`Audiobooks/Author/Series/N - Title/`), with series, covers and look-up of missing details.
- **Online audiobook look-up** from Audible/Audnexus, Hardcover (bring your own key) and Open Library.
- **Choose where your library lives** in Settings ▸ Library, and move it to another disk.
- **Signed and notarized** universal app for Apple Silicon and Intel, with ffmpeg bundled.

### ➕ Added
**Playback**
- Gapless playback, crossfade, Sound Check volume levelling, a 10-band equalizer with presets (per-song presets too).
- Up Next queue, per-song volume, start/stop times and "skip when shuffling", skip counts, output-device menu.
- Mini player, full-screen view, visualizer, Now Playing window, Dock menu, menu-bar item, song notifications.
- Internet radio with live song titles, and podcasts (subscribe, download, play).

**Library**
- Smart playlists, playlist folders, browse by artist, genre and composer, a column browser, and an album grid with covers.
- Get Info with sort fields, grouping, BPM, lyrics and album ratings.
- Duplicate and missing-file finders, a watch folder, undo, backup and restore, several libraries, library XML export.
- Playlist import and export.

**Import, rip and convert**
- CD ripping with error correction and AccurateRip verification; MP3, AAC, ALAC, AIFF and WAV encoders; Create Version.
- Identify by Sound (AcoustID), MusicBrainz tagging and cover art, join tracks, disc burning, printing.

**Devices and audiobooks**
- Innioasis Y2 sync over microSD or USB: autofill, down-convert on sync, play counts read back from the player's log, device presets.
- Audiobooks always go to the device as AAC M4A with chapters; MP4 audiobooks that aren't copy-protected are copied as they are.
- Series and part fields, `cover.jpg` beside each book, multi-part books combined into one chaptered file, and
  "Adopt Existing Audiobooks…" so a drive you already filled isn't duplicated.
- Copy-protected books (AAX/AAXC, protected M4B/M4P) are refused with a clear message.
- Junk files such as `.DS_Store` are cleaned up on sync. Glir never overwrites or deletes files it didn't put there.

**Sharing and automation**
- Library sharing over the local network, a web remote, and Genius-style mixes built from your own listening.
- AppleScript support and Keychain storage for keys and passwords.

### 🔧 Changed
- The default bundle identifier and Keychain service are now `local.user.glir`. Builds from source can set their own with `GLIR_BUNDLE_ID`.

### 🐛 Fixed
- The mini player, Dock menu, menu-bar item and media keys now work with internet radio: they show the song title and station,
  and Play/Pause and volume act on the station.
- Editing tags on an audiobook that has chapters no longer fails with "Tag text incompatible with output codec".

### ⚠️ Known limitations
- AirPlay, disc burning, LAN sharing, full screen, Dock-menu clicks and notification banners are tested in code but not yet on a wide range of hardware.
- Whether the Y2 lets you skip between chapters is unverified. The chapters are in the file either way.
- Move Library copies the library while Glir is open: stop playback and avoid edits while it runs.
- Not included: iTunes Store, Apple Music, DAAP sharing and App Intents.

[Unreleased]: https://github.com/creedofman/glir/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/creedofman/glir/compare/v0.1.5...v0.2.0
[0.1.5]: https://github.com/creedofman/glir/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/creedofman/glir/releases/tag/v0.1.4
