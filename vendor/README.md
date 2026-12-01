# vendor/
Helper binaries bundled into `Glir.app/Contents/Resources`. Git-ignored except this file and `ffmpeg.sha256`; see `THIRD_PARTY_NOTICES.md`.

- `scripts/fetch-fpcalc.sh` puts Chromaprint's `fpcalc` here.
- `scripts/fetch-ffmpeg.sh` downloads pinned static ffmpeg and ffprobe for x86_64 and arm64, checks them against `ffmpeg.sha256`, and combines them into universal binaries (`ffmpeg`, `ffprobe`).

`scripts/build-app.sh` copies them into the app and signs them.
