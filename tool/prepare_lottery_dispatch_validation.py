"""Prepare the isolated Dio dispatch suite without changing project dependencies."""
from pathlib import Path
import hashlib
import json
import re

ROOT = Path(__file__).resolve().parents[1]
TARGET = ROOT / '.validation' / 'lottery-dispatch'
PACKAGES = ('dio', 'cookie_jar', 'http2')
SOURCES = ('lib/http/lottery_dispatch_guard.dart', 'lib/http/retry_interceptor.dart')
TEST = 'test/lottery_dispatch_guard_test.dart'


def lock_entries(text):
    """Read only hosted entries from pub's generated two-space lockfile format."""
    result = {}
    for name, block in re.findall(r'^  ([a-zA-Z0-9_]+):\n(.*?)(?=^  [a-zA-Z0-9_]+:|\Z)', text, re.M | re.S):
        version = re.search(r'^    version: "([0-9][^"\n]*)"$', block, re.M)
        digest = re.search(r'^      sha256: "?([a-f0-9]{64})"?$', block, re.M)
        if version and digest and re.search(r'^    source: hosted$', block, re.M):
            result[name] = {'version': version[1], 'sha256': digest[1]}
    return result


def prepare():
    locked = lock_entries((ROOT / 'pubspec.lock').read_text(encoding='utf-8'))
    missing = set(PACKAGES) - locked.keys()
    if missing:
        raise ValueError(f'Expected hosted lock entries missing: {sorted(missing)}')
    TARGET.mkdir(parents=True, exist_ok=True)
    manifest = {'sources': {}, 'locked_dependencies': {name: locked[name] for name in PACKAGES}}
    for name in (*SOURCES, TEST):
        original = (ROOT / name).read_bytes()
        destination = TARGET / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        if name == TEST:
            text = original.decode('utf-8')
            old = 'package:flutter_test/flutter_test.dart'
            if text.count(old) != 1:
                raise ValueError('Expected exactly one Flutter test import')
            destination.write_text(text.replace(old, 'package:test/test.dart'), encoding='utf-8')
        else:
            destination.write_bytes(original)
        manifest['sources'][name] = hashlib.sha256(original).hexdigest()
    dependencies = ''.join(f"  {name}: {locked[name]['version']}\n" for name in PACKAGES)
    (TARGET / 'pubspec.yaml').write_text(
        'name: PiliPlus\npublish_to: none\nenvironment:\n  sdk: ">=3.13.0 <4.0.0"\n'
        f'dependencies:\n{dependencies}dev_dependencies:\n  test: 1.34.0\n', encoding='utf-8')
    (TARGET / 'source-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    print(TARGET)


def verify():
    manifest = json.loads((TARGET / 'source-manifest.json').read_text(encoding='utf-8'))
    resolved = lock_entries((TARGET / 'pubspec.lock').read_text(encoding='utf-8'))
    current_lock = lock_entries((ROOT / 'pubspec.lock').read_text(encoding='utf-8'))
    for name, expected in manifest['locked_dependencies'].items():
        if resolved.get(name) != expected or current_lock.get(name) != expected:
            raise ValueError(f'Locked dependency version or hash changed: {name}')
    for name, digest in manifest['sources'].items():
        original = (ROOT / name).read_bytes()
        if hashlib.sha256(original).hexdigest() != digest:
            raise ValueError(f'Production source changed during validation: {name}')
        expected = (original.decode('utf-8').replace(
            'package:flutter_test/flutter_test.dart', 'package:test/test.dart').encode('utf-8')
            if name == TEST else original)
        actual = (TARGET / name).read_bytes()
        # write_text uses native newlines on Windows; compare text for the test.
        equal = (actual.decode('utf-8').replace('\r\n', '\n') == expected.decode('utf-8').replace('\r\n', '\n')
                 if name == TEST else actual == expected)
        if not equal:
            raise ValueError(f'Validation mirror differs from production: {name}')
    print('PASS: source identity and locked dependency versions/hashes match.')


if __name__ == '__main__':
    import sys
    if sys.argv[1:] == ['--verify']:
        verify()
    elif not sys.argv[1:]:
        prepare()
    else:
        raise SystemExit('Usage: prepare_lottery_dispatch_validation.py [--verify]')
