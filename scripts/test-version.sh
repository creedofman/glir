#!/bin/bash
# Tiny self-test for scripts/_version.sh (version/build resolution). Run: scripts/test-version.sh
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/_version.sh
fail=0
check() { # desc want got
  [ "$2" = "$3" ] || { echo "FAIL $1: want '$2' got '$3'"; fail=1; }; }
GLIR_VERSION=v1.2.3 GLIR_BUILD=7 resolve_version; check tag "1.2.3 1.2.3 7" "$GLIR_VERSION_FULL $GLIR_VERSION_SHORT $GLIR_BUILD_NUM"
GLIR_VERSION=1.4.0-beta.2 GLIR_BUILD=9 resolve_version; check pre "1.4.0-beta.2 1.4.0 9" "$GLIR_VERSION_FULL $GLIR_VERSION_SHORT $GLIR_BUILD_NUM"
GLIR_VERSION=v2.0-3-gabc123 GLIR_BUILD=1 resolve_version; check describe "2.0 2.0" "${GLIR_VERSION_FULL%%-*} $GLIR_VERSION_SHORT"
GLIR_VERSION=abc1234 GLIR_BUILD=1 resolve_version; check hash "0.0.0-dev 0.0.0" "$GLIR_VERSION_FULL $GLIR_VERSION_SHORT"
[ $fail = 0 ] && echo "version tests OK"; exit $fail
