#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
validation_root="$(cygpath -m "$PWD/.validation")"
mkdir -p "$validation_root/tmp" "$validation_root/user-data" "$validation_root/local-data"
export APPDATA="$validation_root/user-data"
export LOCALAPPDATA="$validation_root/local-data"
export TEMP="$validation_root/tmp"
export TMP="$validation_root/tmp"
export PUB_CACHE="$validation_root/pub-cache"
dart_exe="$validation_root/sdk/dart-sdk/bin/dart.exe"
cd "${LOTTERY_VALIDATION_TARGET:-$validation_root/lottery-models}"
"$dart_exe" pub get --offline
"$dart_exe" test --reporter expanded
"$dart_exe" analyze
