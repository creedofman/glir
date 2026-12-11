# Releasing Glir

A tag named `v*` triggers `.github/workflows/release.yml`: it runs the tests, fetches the bundled tools, builds a universal app, signs it with your Developer ID, makes a DMG, notarizes and staples it, and attaches the DMG plus its SHA-256 to a GitHub Release. If the signing secrets are missing, it still builds and publishes an UNSIGNED pre-release, labelled as such.

## One-time setup
Names only; never paste values into chat, issues or commits.

| Kind | Name | What |
|---|---|---|
| secret | `MACOS_CERT_P12_BASE64` | Developer ID Application certificate + key (.p12), base64 |
| secret | `MACOS_CERT_PASSWORD` | the .p12 export password |
| secret | `SIGN_IDENTITY` | e.g. `Developer ID Application: Your Name (TEAMID)` (a repo variable of the same name also works) |
| secret | `NOTARY_KEY_P8_BASE64` | App Store Connect API key (.p8), base64 |
| variable | `NOTARY_KEY_ID` | the API key ID |
| variable | `NOTARY_ISSUER_ID` | the issuer UUID |
| variable | `BUNDLE_ID` | bundle identifier for releases (default `local.user.glir`) |

The workflow generates the temporary keychain password itself on every run.

1. **Developer ID certificate.** In Xcode (Settings > Accounts > Manage Certificates) or at developer.apple.com create a *Developer ID Application* certificate. In Keychain Access, find it under My Certificates, expand it so the private key is included, right-click > Export, save as `cert.p12` with a password.
2. **Base64 and upload:**
   ```bash
   base64 -i cert.p12 | gh secret set MACOS_CERT_P12_BASE64
   gh secret set MACOS_CERT_PASSWORD        # paste at the prompt, not on the command line
   gh secret set SIGN_IDENTITY              # paste the identity name; `security find-identity -v -p codesigning` lists it
   rm -P cert.p12                           # delete the export afterwards
   ```
   (`base64 -i cert.p12 | pbcopy` then paste works too.)
3. **Notary API key.** At appstoreconnect.apple.com > Users and Access > Integrations > App Store Connect API, create a key (Developer access is enough). Download `AuthKey_XXXX.p8` (only possible once), note the Key ID and Issuer ID.
   ```bash
   base64 -i AuthKey_XXXX.p8 | gh secret set NOTARY_KEY_P8_BASE64
   gh variable set NOTARY_KEY_ID            # prompts for the value
   gh variable set NOTARY_ISSUER_ID
   gh variable set BUNDLE_ID --body "com.yourdomain.glir"   # optional
   rm -P AuthKey_XXXX.p8
   ```
   Key ID and issuer are not secret, but stay out of the repo.
4. A release build takes roughly 15-25 minutes on a macOS runner (minutes are billed at the macOS multiplier for private repositories; public repositories are free).

## Cutting a release
```bash
swift test
git tag v0.1.0 && git push --tags
```
Watch the Actions tab. The DMG appears under Releases as `Glir-0.1.0.dmg` with `Glir-0.1.0.dmg.sha256`. The same release also gets `glir-third-party-sources-0.1.0.tar.gz` (+ `.sha256`): the corresponding source for the bundled GPL/LGPL tools, built by `scripts/fetch-third-party-sources.sh` from the pinned checksums in `vendor/sources.sha256`. Do not publish a release without it. The version comes from the tag; the build number is the workflow run number. You can also run the workflow manually (workflow_dispatch) to get a test DMG as a workflow artifact without publishing.

To build the same thing locally with your own identity:
```bash
scripts/fetch-ffmpeg.sh && scripts/fetch-fpcalc.sh
GLIR_VERSION=0.1.0 GLIR_SIGN_IDENTITY="Developer ID Application: ..." scripts/build-app.sh release --universal
GLIR_VERSION=0.1.0 GLIR_SIGN_IDENTITY="Developer ID Application: ..." scripts/make-dmg.sh
GLIR_NOTARY_KEY_PATH=... GLIR_NOTARY_KEY_ID=... GLIR_NOTARY_ISSUER=... scripts/notarize.sh dist/Glir-0.1.0.dmg
spctl -a -vv -t install dist/Glir-0.1.0.dmg      # should say: accepted, source=Notarized Developer ID
```
Ad-hoc builds (no identity) correctly fail `spctl`.

## Updating bundled ffmpeg
If an upstream ffmpeg site is down, `scripts/fetch-ffmpeg.sh` falls back to the identical universal binaries inside the release DMG named by `FALLBACK_DMG_URL` (pinned in `vendor/ffmpeg.sha256`). A checksum mismatch never falls back. When you bump ffmpeg, point the fallback at the first release that ships the new build, or remove it until there is one.

Edit the URLs in `scripts/fetch-ffmpeg.sh`, run `GLIR_FFMPEG_PRINT_HASHES=1 scripts/fetch-ffmpeg.sh`, review, update `vendor/ffmpeg.sha256`, and update the version in `THIRD_PARTY_NOTICES.md`. Also update the FFmpeg tarball name and checksum in `scripts/fetch-third-party-sources.sh` and `vendor/sources.sha256` (and the same for LAME/Chromaprint if you bump them), check the new builds' `ffmpeg -version` configuration is still GPL v3 without `--enable-nonfree`, and re-read the written offer in `THIRD_PARTY_NOTICES.md`.

## For testers
Download the DMG from Releases, open it, drag Glir to Applications, launch it. Glir creates its library in `~/Music/Glir` on first launch. Glir may ask for access to your Music folder, removable volumes, and the local network (for library sharing). An UNSIGNED test build needs right-click > Open the first time (or System Settings > Privacy & Security > Open Anyway).

## Later milestone: TestFlight / Mac App Store
Not part of this pipeline. It needs the App Sandbox (a different entitlements file with user-selected file access, network client/server, removable volumes), a different certificate pair (Apple Distribution + installer), bundled tools signed with inherited sandbox entitlements (or replaced by AVFoundation), an App Store Connect record, and `xcrun altool`/Transporter upload. Treat it as its own project once the Developer ID releases are stable.

## Release approval and protections

- The release job runs in the GitHub environment `release`. It only accepts `v*` tags and waits for the maintainer to
  approve the run (Actions tab, "Review deployments") before it can use the signing and notarization secrets.
- Only the maintainer can create, move or delete `v*` tags (tag ruleset), and `main` requires a pull request and a passing `test` check
  (the maintainer can bypass).
- For the strongest protection, store the signing secrets as **environment** secrets on `release`
  (`gh secret set NAME --env release`) and delete the repository-level copies.
- Release notes come from `CHANGELOG.md` (the section for the tagged version); see `scripts/release-notes.sh`.
