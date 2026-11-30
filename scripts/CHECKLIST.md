# Glir – Milestone 1: Y2 device checklist

## Steps
1. `bash env-check.sh` → paste the output to Claude.
2. Put the Y2's microSD card in your Mac (or connect the Y2 by USB) and run
   `bash y2-probe.sh /Volumes/<CARD>` → paste the output. Run this **before** the test kit so we see the card in its original state.
3. `brew install ffmpeg` if you don't have it, then `bash y2-testkit.sh /Volumes/<CARD>`.
4. Eject the card, put it back in the Y2, and let the player rescan its library.
5. Work through the checks below and note what you see. Short answers are fine.
6. Plug the card back into the Mac and run `y2-probe.sh` again. This shows whether the Y2 wrote any database or playlist files of its own.

## What to check on the Y2
| # | Test | What to note |
|---|------|--------------|
| A | **T1 Baseline** | Does the album art show in the list and on Now Playing? Are the songs in order 1-2-3? |
| B | **T2 Big Art** (1400 px) | Does the art show? Is browsing slow, or does anything freeze or crash? |
| C | **T3 PNG Art** | Does the art show? |
| D | **T4 ID3v24** | Are the title, artist and album correct? Does the art show? |
| E | **T5 No Track Numbers** | What order do the songs play in? (By title: Song 1-2-3. By filename: 2-3-1.) |
| F | **T6 Café Ünïcode** | Do the accents display correctly, or as garbage characters? |
| G | **T7 Multi Disc** | Is it D1T1, D1T2, D2T1, D2T2, or are the discs mixed together? |
| H | **T8 Compilation** | Under Albums, is it **one** album or three? Under Artists, is it "Various Artists", or are all three artists listed? |
| I | **Playlists (automatic)** | Do any **GlirTest-PL1…PL5** playlists show up without doing anything? Which ones? |
| J | **Playlists (manual import)** | Use Settings → playlist → Import M3U on each one. Which can you select, and which actually play all their songs? |
| K | **Rescan** | Does the Y2 rescan automatically when the card goes in, or do you have to trigger it? Roughly how long does it take? |
| L | **Your existing music** | Anything already on the card that shows wrong (missing art, scrambled albums, wrong order)? |

## Cleanup
When you're finished, delete `GlirTest/`, the `GlirTest-PL*` files at the card's root, and `Playlists/GlirTest-PL4-dotdot.m3u`.
