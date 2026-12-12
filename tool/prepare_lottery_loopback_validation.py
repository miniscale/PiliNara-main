"""Prepare/verify a dedicated loopback mirror; never alters the original package."""
from pathlib import Path
import hashlib
import json
import re
import sys
import os

ROOT = Path(__file__).resolve().parents[1]
RUN_NAME = os.environ.get('LOTTERY_LOOPBACK_RUN', 'run1')
if not re.fullmatch(r'[a-z0-9][a-z0-9-]*', RUN_NAME):
    raise ValueError('LOTTERY_LOOPBACK_RUN must be a simple lowercase run name')
TARGET = ROOT / '.validation' / 'round71-loopback' / RUN_NAME
PACKAGES = ('dio', 'cookie_jar', 'http2')
SOURCES = ('lib/http/lottery_dispatch_guard.dart', 'lib/http/retry_interceptor.dart')
TEST = 'test/live_dispatch_loopback_test.dart'
ENTRIES = ('tool/prepare_lottery_loopback_validation.py', 'tool/run_lottery_loopback_validation.sh')
PROTECTED = ('pubspec.yaml', 'pubspec.lock', '.dart_tool/package_config.json',
    'test/lottery_dispatch_guard_test.dart', 'test/live_lottery_http_test.dart',
    'lib/http/init.dart', 'lib/http/live_lottery.dart',
    'tool/prepare_lottery_dispatch_validation.py', 'tool/run_lottery_dispatch_validation.sh',
    'docs/lottery_runtime_check.md', 'docs/lottery_dispatch_validation.md',
    '.validation/round61-dispatch.log', '.validation/dispatch-runner-result.log',
    '.validation/lottery-dispatch/source-manifest.json', '.validation/lottery-dispatch/pubspec.lock')


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def lock_entries(path):
    text = path.read_text(encoding='utf-8')
    entries = {}
    for name, block in re.findall(r'^  (\w+):\n(.*?)(?=^  \w+:|\Z)', text, re.M | re.S):
        version = re.search(r'^    version: "([^"\n]+)"$', block, re.M)
        sha = re.search(r'^      sha256: "?([a-f0-9]{64})"?$', block, re.M)
        if version and sha and re.search(r'^    source: hosted$', block, re.M):
            entries[name] = {'version': version[1], 'sha256': sha[1]}
    return entries


def mirrored(name):
    content = (ROOT / name).read_bytes()
    if name == TEST:
        text = content.decode('utf-8').replace('\r\n', '\n')
        old = 'package:flutter_test/flutter_test.dart'
        if text.count(old) != 1:
            raise ValueError('Expected one flutter_test import')
        return text.replace(old, 'package:test/test.dart').encode('utf-8')
    return content


def prepare():
    if (TARGET / 'source-manifest.json').exists():
        raise ValueError('Dedicated target already prepared; refusing to overwrite evidence')
    locked = lock_entries(ROOT / 'pubspec.lock')
    dependencies = {name: locked[name] for name in PACKAGES}
    TARGET.mkdir(parents=True, exist_ok=True)
    snapshots = {name: digest(ROOT / name) for name in (*SOURCES, TEST, *ENTRIES, *PROTECTED)
                 if (ROOT / name).is_file()}
    for name in (*SOURCES, TEST):
        dest = TARGET / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(mirrored(name))
    pubspec = ('name: PiliPlus\npublish_to: none\nenvironment:\n  sdk: ">=3.13.0 <4.0.0"\n'
        + 'dependencies:\n' + ''.join(f"  {name}: {item['version']}\n" for name, item in dependencies.items())
        + 'dev_dependencies:\n  test: 1.34.0\n')
    (TARGET / 'pubspec.yaml').write_text(pubspec, encoding='utf-8')
    manifest = {'source_before': snapshots, 'locked_dependencies': dependencies,
                'mirror_pubspec_sha256': digest(TARGET / 'pubspec.yaml')}
    (TARGET / 'source-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    print('Prepared dedicated loopback mirror:', TARGET)


def verify():
    manifest = json.loads((TARGET / 'source-manifest.json').read_text(encoding='utf-8'))
    current = {name: digest(ROOT / name) for name in manifest['source_before']}
    if current != manifest['source_before']:
        raise ValueError('Source or protected evidence changed during validation')
    for name in (*SOURCES, TEST):
        if (TARGET / name).read_bytes() != mirrored(name):
            raise ValueError(f'Mirror mismatch: {name}')
    for path in [ROOT / 'pubspec.lock', TARGET / 'pubspec.lock']:
        resolved = lock_entries(path)
        for name, expected in manifest['locked_dependencies'].items():
            if resolved.get(name) != expected:
                raise ValueError(f'Locked dependency mismatch: {name}')
    if digest(TARGET / 'pubspec.yaml') != manifest['mirror_pubspec_sha256']:
        raise ValueError('Mirror pubspec changed')
    result = {'source_after': current, 'source_unchanged': True, 'mirrors_match': True,
              'locked_dependencies_match': True}
    (TARGET / 'identity.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    print('PASS: source/protected evidence unchanged; mirrors and locked dependencies match')


def result(outcome):
    names = ('sdk-version', 'prepare', 'pub-get', 'verify-before', 'tests', 'analyze', 'verify-after')
    stages = {}
    for name in names:
        log = TARGET / f'{name}.log'
        status = TARGET / f'{name}.exit'
        stages[name] = {'exit': int(status.read_text()) if status.is_file() else None,
                        'log_sha256': digest(log) if log.is_file() else None}
    tests = TARGET / 'tests.log'
    matches = re.findall(r'\+(\d+): All tests passed!', tests.read_text(encoding='utf-8')) if tests.is_file() else []
    count = int(matches[-1]) if matches else None
    success = outcome == 0 and all(item['exit'] == 0 for item in stages.values()) and count == 13
    summary = {'exit': outcome, 'complete': success, 'tests_passed': count, 'stages': stages,
               'dart_executable': os.environ.get('DART_EXE'),
               'scope': 'HTTP/1.1 loopback Dio adapter only; no LiveLotteryHttp/AccountManager/Flutter/HTTP2/TLS',
               'new_files': {name: digest(ROOT / name) for name in (TEST, *ENTRIES)}}
    for name in ('source-manifest.json', 'identity.json'):
        path = TARGET / name
        summary[name + '_sha256'] = digest(path) if path.is_file() else None
    (TARGET / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    print('Loopback result:', TARGET / 'summary.json', 'complete=', success)
    if outcome == 0 and not success:
        raise SystemExit('Runner result was incomplete')


if __name__ == '__main__':
    if sys.argv[1:] == ['--verify']:
        verify()
    elif len(sys.argv) == 3 and sys.argv[1] == '--result':
        result(int(sys.argv[2]))
    elif not sys.argv[1:]:
        prepare()
    else:
        raise SystemExit('Usage: prepare_lottery_loopback_validation.py [--verify|--result EXIT]')
