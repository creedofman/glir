# Screenshot provenance

Every image here is produced by `scripts/make-screenshots.sh` from **generated demo data only**:

- music: synthesised audio (silence or simple tones) with invented artists and album names (`scripts/make-demo-library.sh`);
- cover art: ffmpeg test patterns and gradients, not real album artwork;
- audiobooks: invented titles (`scripts/make-demo-audiobooks.sh`); the lookup sheet shows canned, invented answers (`scripts/make-book-lookup-stub.sh`, `GLIR_LOOKUP_STUB`), not real catalogue data;
- the device is a throwaway FAT32 disk image, and the app runs against a throwaway library (`GLIR_LIBRARY_ROOT`), so no real library, drive or device appears.

Images are single-window snapshots rendered by the app itself (no screen capture). To refresh them: build the app, then run `scripts/make-screenshots.sh` (set `GLIR_SHOTS_APP` to use another build).
