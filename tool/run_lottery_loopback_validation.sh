#!/usr/bin/env bash
# Real HTTP/1.1 loopback sockets; never calls the original Flutter runner.
set -euo pipefail
cd "$(dirname "$0")/.."
repo_root="$PWD"
if command -v cygpath >/dev/null 2>&1; then
  native_root="$(cygpath -m "$repo_root")"
else
  native_root="$repo_root"
fi
export LOTTERY_LOOPBACK_RUN="${LOTTERY_LOOPBACK_RUN:-run1}"
if [[ ! "$LOTTERY_LOOPBACK_RUN" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
  echo 'LOTTERY_LOOPBACK_RUN must be a simple lowercase run name.' >&2
  exit 2
fi
validation_root="$native_root/.validation/round71-loopback/$LOTTERY_LOOPBACK_RUN"
python_exe="${PYTHON_EXE:-python}"
if [[ -n "${DART_EXE:-}" ]]; then
  dart_exe="$DART_EXE"
elif [[ -f "$repo_root/.validation/sdk/dart-sdk/bin/dart.exe" ]]; then
  dart_exe="$native_root/.validation/sdk/dart-sdk/bin/dart.exe"
else
  dart_exe="$(command -v dart)"
fi
mkdir -p "$validation_root"
if ! (set -o noclobber; printf 'RUN_STARTED\n' > "$validation_root/RUN_STARTED") 2>/dev/null; then
  echo 'Dedicated output already started; refusing to overwrite evidence.' >&2
  exit 1
fi
mkdir -p "$validation_root/tmp" "$validation_root/user-data" "$validation_root/local-data"
export APPDATA="$validation_root/user-data"
export LOCALAPPDATA="$validation_root/local-data"
export TEMP="$validation_root/tmp"
export TMP="$TEMP"
export PUB_CACHE="${PUB_CACHE:-$native_root/.validation/pub-cache}"
export DART_EXE="$dart_exe"
finish() {
  outcome=$?
  trap - EXIT
  "$python_exe" "$native_root/tool/prepare_lottery_loopback_validation.py" --result "$outcome"
  exit "$outcome"
}
trap finish EXIT
stage() {
  local stage_name="$1"
  shift
  local outcome=0
  if "$@" > "$validation_root/$stage_name.log" 2>&1; then
    outcome=0
  else
    outcome=$?
  fi
  printf '\nEXIT:%s\n' "$outcome" >> "$validation_root/$stage_name.log"
  printf '%s\n' "$outcome" > "$validation_root/$stage_name.exit"
  printf '%s EXIT:%s\n' "$stage_name" "$outcome"
  return "$outcome"
}
stage sdk-version "$dart_exe" --version
stage prepare "$python_exe" "$native_root/tool/prepare_lottery_loopback_validation.py"
cd "$validation_root"
stage pub-get "$dart_exe" pub get --offline
stage verify-before "$python_exe" "$native_root/tool/prepare_lottery_loopback_validation.py" --verify
stage tests "$dart_exe" test --reporter expanded --concurrency 1 test/live_dispatch_loopback_test.dart
stage analyze "$dart_exe" analyze lib test
stage verify-after "$python_exe" "$native_root/tool/prepare_lottery_loopback_validation.py" --verify
