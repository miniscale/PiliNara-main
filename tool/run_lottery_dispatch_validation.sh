#!/usr/bin/env bash
# Isolated transport suite; does not run Flutter/AccountManager integration tests.
set -euo pipefail
cd "$(dirname "$0")/.."
repo_root="$PWD"
if command -v cygpath >/dev/null 2>&1; then
  native_root="$(cygpath -m "$repo_root")"
else
  native_root="$repo_root"
fi
validation_root="$native_root/.validation/lottery-dispatch"
python_exe="${PYTHON_EXE:-python}"
if [[ -n "${DART_EXE:-}" ]]; then
  dart_exe="$DART_EXE"
elif [[ -f "$repo_root/.validation/sdk/dart-sdk/bin/dart.exe" ]]; then
  dart_exe="$native_root/.validation/sdk/dart-sdk/bin/dart.exe"
else
  dart_exe="$(command -v dart)"
fi
mkdir -p "$validation_root/tmp" "$validation_root/user-data" "$validation_root/local-data"
export APPDATA="$validation_root/user-data"
export LOCALAPPDATA="$validation_root/local-data"
export TEMP="$validation_root/tmp"
export TMP="$TEMP"
export PUB_CACHE="${PUB_CACHE:-$native_root/.validation/pub-cache}"
"$python_exe" "$native_root/tool/prepare_lottery_dispatch_validation.py"
cd "$validation_root"
"$dart_exe" pub get --offline
"$python_exe" "$native_root/tool/prepare_lottery_dispatch_validation.py" --verify
"$dart_exe" test --reporter expanded
"$dart_exe" analyze lib test
"$python_exe" "$native_root/tool/prepare_lottery_dispatch_validation.py" --verify
