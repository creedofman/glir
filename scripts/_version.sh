#!/bin/bash
# Prints "VERSION BUILD" for the app bundle. Sourced/used by build-app.sh and tests.
#   GLIR_VERSION  explicit version (a leading "v" is stripped); else `git describe --tags`; else 0.0.0-dev
#   GLIR_BUILD    explicit build number; else git commit count; else 1
# CFBundleShortVersionString must be numeric (x.y.z); any "-suffix" is dropped from it and kept in GLIR_VERSION_FULL.
resolve_version() {
  local v="${GLIR_VERSION:-}"
  [ -n "$v" ] || v=$(git describe --tags --always --dirty 2>/dev/null || true)
  [ -n "$v" ] || v="0.0.0-dev"
  v="${v#v}"
  # a bare commit hash (no tags yet) is not a version
  case "$v" in [0-9]*.[0-9]*) ;; *) v="0.0.0-dev" ;; esac
  GLIR_VERSION_FULL="$v"
  GLIR_VERSION_SHORT=$(printf '%s' "$v" | sed -E 's/^([0-9]+(\.[0-9]+){0,2}).*/\1/')
  GLIR_BUILD_NUM="${GLIR_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
}
