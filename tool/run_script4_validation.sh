#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
validation_root="$(cygpath -m "$PWD/.validation")"
export APPDATA="$validation_root/user-data"
export LOCALAPPDATA="$validation_root/local-data"
export TEMP="$validation_root/tmp"
export TMP="$validation_root/tmp"
export PUB_CACHE="$validation_root/pub-cache"
export LOTTERY_VALIDATION_TARGET="$validation_root/script4-models"
"/c/Users/minis/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/python.exe" tool/prepare_lottery_validation.py
cd "$LOTTERY_VALIDATION_TARGET"
"$validation_root/sdk/dart-sdk/bin/dart.exe" pub get --offline
"$validation_root/sdk/dart-sdk/bin/dart.exe" test test/lottery_result_poll_test.dart test/lottery_script_sync_test.dart test/lottery_config_import_test.dart test/lottery_discovery_test.dart test/lottery_activity_test.dart --reporter expanded
"$validation_root/sdk/dart-sdk/bin/dart.exe" analyze lib/models_new/live/lottery_result_poll.dart test/lottery_result_poll_test.dart
