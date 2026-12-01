#!/bin/bash
# Installs a pre-commit hook that blocks commits whose staged changes contain API keys / tokens.
# Same patterns as Tests/GlirCoreTests/BookLookupTests.swift (NoSecretsInRepoTests).
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
hook="$root/.git/hooks/pre-commit"
mkdir -p "$root/.git/hooks"
cat > "$hook" <<'HOOK'
#!/bin/bash
# Glir secret scan (installed by scripts/install-git-hooks.sh)
added="$(git diff --cached -U0 --no-color --diff-filter=ACMR | grep -E '^\+' | grep -vE '^\+\+\+' || true)"
fail=0
check() { # name, ERE
  if printf '%s\n' "$added" | grep -Eq -- "$2"; then echo "pre-commit: blocked - staged changes look like they contain a $1" >&2; fail=1; fi
}
check "bearer token"             'Bearer ey[J]'
check "JWT"                      'ey[J][A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\.'
check "Hardcover key assignment" '[Hh][Aa][Rr][Dd][Cc][Oo][Vv][Ee][Rr][A-Za-z0-9_]*[[:space:]]*[:=][[:space:]]*["'"'"']?[A-Za-z0-9_-]{40,}'
staged="$(git diff --cached --name-only --diff-filter=ACMR || true)"
if printf '%s\n' "$staged" | grep -Eq '(^|/)(\.env|secrets\.[^/]*|[^/]*\.(key|secret))$'; then
  echo "pre-commit: blocked - a secrets file (.env, *.key, *.secret, secrets.*) is staged" >&2; fail=1
fi
if [ "$fail" -ne 0 ]; then
  echo "Remove the secret (keys belong in the macOS Keychain via Settings > Lookup), then commit again." >&2
  exit 1
fi
exit 0
HOOK
chmod +x "$hook"
echo "Installed $hook"
