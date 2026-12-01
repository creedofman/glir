# Security policy

## Reporting a vulnerability
Please **do not open a public issue** for a security problem. Use GitHub's private reporting instead:
**Security tab > "Report a vulnerability"** on https://github.com/creedofman/glir (a private security advisory).

Include the Glir version (Glir > About Glir), macOS version, what you did, and what you expected. If you can, say whether it needs a shared library, a crafted audio/ebook file, a malicious feed, or a hostile device.

This is a one-person hobby project, so there is no formal SLA. I aim to acknowledge a report within about a week and to fix confirmed issues in the next release, crediting you if you like.

## Scope
Glir's own code: library and tag handling, device sync, the optional library-sharing server and web remote, podcast/radio/lookup networking, Keychain handling, and the release pipeline. Vulnerabilities in the bundled FFmpeg, LAME or Chromaprint belong upstream (see `THIRD_PARTY_NOTICES.md`); tell me too if a bundled version needs updating.

## Supported versions
Only the latest release is supported.

## Things worth knowing
- Sharing and the web remote are **off by default**, local-network only, and protected by an optional password/PIN.
- API keys and passwords (AcoustID, Hardcover, sharing) live in the macOS Keychain, never in the library, backups or logs. If you find one anywhere else, that is a bug worth reporting.
