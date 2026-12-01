# Contributing to Glir

Thanks for helping. Glir is a small, single-maintainer project; clear, small pull requests are easiest to review.

## Getting started
```bash
git clone https://github.com/creedofman/glir.git && cd glir
scripts/install-git-hooks.sh        # pre-commit secret/path checks
swift test                          # unit tests (no network, no real devices)
scripts/build-app.sh release        # -> build/Glir.app (ad-hoc signed)
```
Use a throwaway library while developing: `GLIR_LIBRARY_ROOT=/tmp/glir-dev build/Glir.app/Contents/MacOS/Glir`. In that mode real devices are ignored. See the README's *Development harness* section for the demo hooks.

## Pull requests
- One topic per PR. Describe what changed and how you tested it.
- Add or update tests for core logic (`Tests/GlirCoreTests`). Tests must not touch the network, your real library or real devices.
- Keep UI code in `Sources/Glir` and everything testable in `Sources/GlirCore`.
- Never commit secrets, personal paths, real library contents, copyrighted covers/audio, or built binaries. `NoSecretsInRepoTests` and the pre-commit hook enforce part of this.
- Licensing: by contributing you agree your contribution is licensed under the project's MIT licence. Do not paste code you cannot relicense under MIT.

## AI-assisted contributions
Glir itself was built with Claude (Anthropic) as an AI coding assistant, directed and reviewed by the maintainer, and commits from those sessions carry a `Co-Authored-By: Claude ...` trailer. **AI-assisted contributions are welcome**, on these terms:
- Say so in the PR description (which tool, roughly what it did), and keep the tool's `Co-Authored-By` trailer if it adds one.
- You are responsible for the change: you have read it, run `swift test`, and can explain it. Unreviewed generated output will be closed.
- Generated code must not copy incompatibly licensed code; the same licensing rule applies as for hand-written code.

## Reporting bugs and ideas
Use the issue templates. For security problems follow [SECURITY.md](../SECURITY.md) instead. Please be kind: see the [Code of Conduct](../CODE_OF_CONDUCT.md).
