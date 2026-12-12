"""Read-only, offline lottery validation evidence verifier (Python standard library)."""
import argparse
import ast
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shlex
import sys
from urllib.parse import unquote, urlparse

LABELS = ('prepare', 'model-version', 'flutter-dart-version', 'model-pub-get',
          'models', 'model-analyze', 'flutter-analyze')
EXCLUDED = {'test/live_lottery_http_test.dart', 'test/lottery_dispatch_guard_test.dart',
            'test/lottery_assistant_widget_test.dart'}
SCRIPT_PATHS = ('tool/prepare_lottery_validation.py', 'tool/run_lottery_flutter_validation.sh')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def aggregate(entries):
    # Historical runner uses literal backslash+n, not a newline.
    return sha(''.join(f'{k} {v}\\n' for k, v in sorted(entries.items())).encode())


def safe_path(base, name):
    """Reject traversal, absolute paths and links, including links inside the root."""
    if not isinstance(name, str) or '\\' in name or ':' in name:
        raise ValueError('unsafe path')
    relative = PurePosixPath(name)
    if relative.is_absolute() or '..' in relative.parts or not relative.parts:
        raise ValueError('unsafe path')
    path = base
    for part in relative.parts:
        path = path / part
        if path.is_symlink() or (hasattr(path, 'is_junction') and path.is_junction()):
            raise ValueError('linked path')
    if not path.resolve().is_relative_to(base.resolve()):
        raise ValueError('outside root')
    return path


def files(base, folder, suffix=None):
    """Walk without silently skipping unreadable directories (Path.rglob can skip)."""
    start = safe_path(base, folder)
    if not start.is_dir():
        raise FileNotFoundError('directory missing')
    found = {}
    def walk(directory):
        for child in sorted(directory.iterdir()):
            rel = child.relative_to(base).as_posix()
            safe_path(base, rel)
            if child.is_dir():
                walk(child)
            elif child.is_file() and (suffix is None or child.suffix == suffix):
                found[rel] = sha(child.read_bytes())
            elif not child.is_file():
                raise ValueError('nonregular file')
    walk(start)
    return found


def load(path):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError('duplicate JSON key')
            result[key] = value
        return result
    return json.loads(path.read_text(encoding='utf-8'), object_pairs_hook=unique)


def hash_map(value):
    if not isinstance(value, dict) or not value:
        raise ValueError('empty or invalid manifest')
    if any(not isinstance(k, str) or not isinstance(v, str) or
           re.fullmatch('[0-9a-f]{64}', v) is None for k, v in value.items()):
        raise ValueError('invalid manifest')
    return value


def candidate_test_paths(root):
    result = set()
    for p in files(root, 'test', '.dart'):
        name = PurePosixPath(p).name
        if PurePosixPath(p).parent.as_posix() == 'test' and (
                name.startswith(('lottery', 'live_lottery')) and name.endswith('_test.dart')
                or name == 'account_selection_test.dart'):
            result.add(p)
    return result


def runtime_exclusions(root, names):
    """Explicit, existing test paths only; never suppress a model library or glob."""
    if not isinstance(names, (tuple, list, set, frozenset)):
        raise ValueError('invalid runtime exclusions')
    candidates = candidate_test_paths(root)
    for name in names:
        if not isinstance(name, str) or name not in candidates:
            raise ValueError('unknown runtime test exclusion')
        safe_path(root, name)
    return set(names) | (EXCLUDED & candidates)


def expected_paths(root, runtime_test_exclusions=()):
    libs = files(root, 'lib/models_new/live', '.dart')
    result = {p for p in libs if PurePosixPath(p).name.startswith('lottery')}
    result.add('lib/utils/accounts/selection.dart')
    return result | (candidate_test_paths(root) - runtime_exclusions(root, runtime_test_exclusions))


def prepare_paths(text):
    """Parse the known declarative copy loops; never import or execute the preparer."""
    tree = ast.parse(text)
    result = {'lib/utils/accounts/selection.dart'}
    loops = 0
    for node in tree.body:
        if not isinstance(node, ast.For) or not isinstance(node.target, ast.Name) or node.target.id != 'name':
            continue
        names = ast.literal_eval(node.iter)
        if not isinstance(names, (tuple, list)) or not names or not all(isinstance(n, str) for n in names):
            raise ValueError('unknown prepare list')
        prefix = 'test/' if all(n.endswith('_test.dart') for n in names) else 'lib/models_new/live/'
        result.update(prefix + name for name in names)
        loops += 1
    if loops != 2:
        raise ValueError('unknown prepare layout')
    return result


def analysis_paths(text, run_name):
    """Accept only the runner's known, unconditional eleven-line shell layout."""
    prefix = ['#!/usr/bin/env bash', 'set -euo pipefail',
              'cd "$(dirname "$0")/../.."',
              'validation_root="$(cygpath -m "$PWD/.validation")"',
              'export APPDATA="$validation_root/' + run_name + '/user-data"',
              'export LOCALAPPDATA="$validation_root/' + run_name + '/local-data"',
              'export TEMP="$validation_root/' + run_name + '/tmp"',
              'export TMP="$validation_root/' + run_name + '/tmp"',
              'export PUB_CACHE="$validation_root/pub-cache"',
              '"$validation_root/flutter/bin/flutter" --version']
    lines = text.strip().splitlines()
    if len(lines) != 11 or lines[:10] != prefix:
        raise ValueError('unknown analyzer shell layout')
    executable_prefix = '"$validation_root/flutter/bin/cache/dart-sdk/bin/dart.exe" analyze '
    if not lines[10].startswith(executable_prefix):
        raise ValueError('unknown analyzer executable quoting')
    words = shlex.split(lines[10])
    if words[:2] != ['$validation_root/flutter/bin/cache/dart-sdk/bin/dart.exe', 'analyze']:
        raise ValueError('unknown analyzer command')
    paths = words[2:]
    if not paths or len(paths) != len(set(paths)) or any(
            re.fullmatch(r'(?:lib|test)/[A-Za-z0-9_./-]+\.dart', p) is None or
            '..' in PurePosixPath(p).parts for p in paths):
        raise ValueError('unknown analyzer arguments')
    return set(paths)


def verify(run, root, require_script_binding=False, runtime_test_exclusions=()):
    run, root = Path(run).resolve(), Path(root).resolve()
    checks, errors, details = {}, [], {}
    result = {'schema_version': 1, 'status': 'failed', 'exit': 1, 'all_passed': False,
              'checks': checks, 'errors': errors, 'details': details,
              'scope': {'execution': 'offline_read_only', 'model_tests': 'pure_Dart_mirror',
                        'real_dependencies': 'static_analysis_only', 'flutter_runtime_tests': 'not_executed'},
              'limitations': []}
    def check(name, ok):
        checks[name] = bool(ok)
    def section(name, fn):
        try:
            fn()
        except Exception as exc:
            checks[name] = False
            # Never expose exception text, traceback, input values, or log content.
            errors.append({'section': name, 'code': 'unreadable_or_invalid_evidence',
                           'exception_type': type(exc).__name__})
    check('run_layout', run.parent == root / '.validation')
    summary = {}
    def read_summary():
        summary.update(load(safe_path(run, 'summary.json')))
        details['summary_sha256'] = sha(safe_path(run, 'summary.json').read_bytes())
        details['recorded_run_status'] = summary.get('status') if summary.get('status') in ('passed', 'failed', 'running') else 'invalid'
        check('summary_passed', summary['status'] == 'passed' and type(summary['exit']) is int and summary['exit'] == 0)
        check('summary_no_exception', not summary.get('exception'))
        check('summary_claims', all(summary[k] is True for k in (
            'source_unchanged', 'protected_paths_unchanged', 'round68_evidence_unchanged',
            'mirror_unchanged', 'mirror_matches_source')))
    section('summary', read_summary)

    def source():
        before = hash_map(load(safe_path(run, 'source-before.json')))
        after = hash_map(load(safe_path(run, 'source-after.json')))
        now = {**files(root, 'lib'), **files(root, 'test')}
        check('source_before_after_current', before == after == now)
        check('source_count', len(now) == summary['source_file_count'])
        check('source_aggregates', aggregate(now) == summary['source_before_aggregate'] == summary['source_after_aggregate'])
        details['source_file_count'] = len(now)
    section('source', source)

    def protected(group):
        before = hash_map(load(safe_path(run, group + '-before.json')))
        after = hash_map(load(safe_path(run, group + '-after.json')))
        # Legacy evidence maps were written using Windows separators.
        now = {name: sha(safe_path(root, name.replace('\\', '/')).read_bytes()) for name in before}
        check(group + '_before_after_current', before == after == now)
        details[group + '_file_count'] = len(before)
        if group == 'protected':
            required = {'pubspec.yaml', 'pubspec.lock', '.dart_tool/package_config.json',
                        'ios/Runner/AppDelegate.swift', 'macos/Runner/MainFlutterWindow.swift',
                        'android/app/src/main/kotlin/com/example/pilinara/LotteryNotifications.kt',
                        'lib/http/live_lottery.dart', 'lib/http/lottery_dispatch_guard.dart'}
            check('protected_required_scope', required <= set(before))
            check('protected_summary', before == summary['protected_paths_before'] and after == summary['protected_paths_after'])
            config_hash = now['.dart_tool/package_config.json']
            check('package_config_hashes', config_hash == summary['package_config_sha256_before'] == summary['package_config_sha256_after'])
    for group in ('protected', 'round68-evidence'):
        section(group, lambda group=group: protected(group))

    def mirror():
        excluded = runtime_exclusions(root, runtime_test_exclusions)
        expected = expected_paths(root, runtime_test_exclusions)
        result['scope']['runtime_test_exclusions'] = sorted(excluded)
        actual = {**files(run, 'models/lib', '.dart'), **files(run, 'models/test', '.dart')}
        actual = {p.removeprefix('models/'): v for p, v in actual.items()}
        check('prepare_exact_source_scope', prepare_paths(safe_path(root, SCRIPT_PATHS[0]).read_text(encoding='utf-8')) == expected)
        check('mirror_exact_source_scope', set(actual) == expected)
        details['mirror_counts'] = {folder: sum(p.startswith(folder + '/') for p in expected) for folder in ('lib', 'test')}
        details['mirror_missing'] = sorted(expected - set(actual))
        details['mirror_extra'] = sorted(set(actual) - expected)
        for phase in ('before', 'after'):
            recorded = summary['mirror_' + phase]
            manifest = hash_map(recorded['hashes'])
            check('mirror_' + phase + '_exact_scope', set(manifest) == expected)
            check('mirror_' + phase + '_hashes', manifest == actual)
            check('mirror_' + phase + '_aggregate', aggregate(manifest) == recorded['aggregate'])
            check('mirror_' + phase + '_claims', recorded['mismatches'] == [] and recorded['required_present'] is True)
            check('mirror_' + phase + '_counts', recorded['counts'] == details['mirror_counts'])
        mismatches = []
        for name in sorted(expected):
            text = safe_path(root, name).read_text(encoding='utf-8')
            if name.startswith('test/'):
                text = text.replace('package:flutter_test/flutter_test.dart', 'package:test/test.dart')
            if safe_path(run, 'models/' + name).read_text(encoding='utf-8') != text:
                mismatches.append(name)
        check('mirror_normalized_current_source', not mismatches)
        details['mirror_content_mismatches'] = mismatches
        script = safe_path(run, 'flutter-analyze.sh').read_text(encoding='utf-8')
        paths = analysis_paths(script, run.name)
        check('real_analysis_shell_layout', True)
        check('real_analysis_covers_model_and_excluded', expected | excluded <= paths)
        for name in paths:
            safe_path(root, name).stat()
    section('mirror', mirror)

    def logs():
        steps = summary['steps']
        check('steps_exactly_once', len(steps) == len(LABELS) and {s['label'] for s in steps} == set(LABELS))
        check('steps_order', [s['label'] for s in steps] == list(LABELS))
        for label in LABELS:
            def one(label=label):
                rows = [s for s in steps if s['label'] == label]
                if len(rows) != 1:
                    raise ValueError('duplicate or missing step')
                step = rows[0]
                path = safe_path(run, label + '.log')
                data = path.read_bytes()
                text = data.decode('utf-8')
                lines = text.splitlines()
                check(label + '_header', len(lines) >= 2 and lines[0].startswith('COMMAND ') and json.loads(lines[0][8:]) == step['command'] and lines[1] == 'CWD ' + step['cwd'])
                command = step['command']
                expected_cwd = run / 'models' if label in ('models', 'model-analyze', 'model-pub-get') else root
                check(label + '_cwd', Path(step['cwd']).resolve() == expected_cwd)
                model_dart = root / '.validation/sdk/dart-sdk/bin/dart.exe'
                flutter_dart = root / '.validation/flutter/bin/cache/dart-sdk/bin/dart.exe'
                if not isinstance(command, list) or not command or not all(isinstance(arg, str) for arg in command):
                    raise ValueError('invalid command')
                if label == 'prepare':
                    command_ok = (len(command) == 2 and Path(command[0]).name.lower() in ('python', 'python.exe', 'python3', 'python3.exe') and command[1] == SCRIPT_PATHS[0])
                elif label == 'flutter-analyze':
                    command_ok = len(command) == 2 and command[0] == 'bash' and Path(command[1]).resolve() == run / 'flutter-analyze.sh'
                else:
                    arguments = {'model-version': ['--version'], 'flutter-dart-version': ['--version'],
                                 'model-pub-get': ['pub', 'get', '--offline'],
                                 'models': ['test', '--reporter', 'expanded'], 'model-analyze': ['analyze']}
                    executable = flutter_dart if label == 'flutter-dart-version' else model_dart
                    command_ok = Path(command[0]).resolve() == executable and command[1:] == arguments[label]
                check(label + '_command', command_ok)
                check(label + '_log_hash', sha(data) == step['sha256'])
                check(label + '_log_path', Path(step['log']).resolve() == path.resolve())
                exits = re.findall(r'^EXIT (-?\d+)\s*$', text, re.MULTILINE)
                check(label + '_exit', type(step['exit']) is int and step['exit'] == 0 and exits == ['0'] and text.strip().splitlines()[-1] == 'EXIT 0')
                if label in ('models', 'model-analyze', 'flutter-analyze'):
                    counts = {kind: len(re.findall(r'^\s*' + kind + r' - ', text, re.MULTILINE)) for kind in ('error', 'warning', 'info')}
                    check(label + '_severity', counts == summary['severity'][label] and counts['error'] == counts['warning'] == 0)
                    if label != 'models':
                        completions = [line.strip() for line in lines if re.fullmatch(r'(?:[0-9]+ issues? found\.|No issues found!)', line.strip())]
                        complete = (len(completions) == 1 and (
                            completions[0] == 'No issues found!' and sum(counts.values()) == 0 or
                            completions[0] != 'No issues found!' and int(completions[0].split()[0]) == sum(counts.values())))
                        check(label + '_complete', complete)
                if label == 'models':
                    clock = r'^\d{2}:\d{2}(?::\d{2})? '
                    passed = re.findall(clock + r'\+(\d+): All tests passed!\s*$', text, re.MULTILINE)
                    progress = re.findall(clock + r'\+(\d+)', text, re.MULTILINE)
                    failure = re.search(
                        r'^(?:\d{2}:\d{2}(?::\d{2})? )?Some tests failed\.?\s*$'
                        r'|^\d{2}:\d{2}(?::\d{2})? \+\d+(?: ~\d+)? -[1-9]\d*:'
                        r'|^(?:Failed to load\b|Unhandled exception\b|Error:)',
                        text, re.MULTILINE | re.IGNORECASE)
                    runner_lines = [line for line in lines if re.match(clock, line)]
                    check('models_success_terminal', bool(runner_lines) and re.fullmatch(
                        clock + r'\+\d+: All tests passed!\s*', runner_lines[-1]) is not None)
                    check('models_no_failure_markers', failure is None)
                    check('models_count', bool(passed) and len(passed) == 1 and int(passed[0]) > 0 and type(summary['test_pass_count']) is int and type(summary['test_last_progress_pass_count']) is int and int(passed[0]) == summary['test_pass_count'] == summary['test_last_progress_pass_count'] == int(progress[-1]) and summary['all_tests_passed'] is True)
                    details['model_test_count'] = int(passed[0]) if passed else None
            section('log_' + label, one)
    section('logs', logs)

    def dependencies():
        config = load(safe_path(root, '.dart_tool/package_config.json'))
        expected = {'PiliPlus': root, 'flutter': root / '.validation/flutter/packages/flutter',
                    'flutter_test': root / '.validation/flutter/packages/flutter_test'}
        for name, target in expected.items():
            entries = [p for p in config['packages'] if p['name'] == name]
            if len(entries) != 1:
                raise ValueError('dependency missing or duplicate')
            uri = entries[0]['rootUri']
            parsed = urlparse(uri)
            if parsed.scheme not in ('', 'file') or parsed.netloc:
                raise ValueError('nonlocal package')
            resolved = Path(unquote(parsed.path).lstrip('/') if sys.platform == 'win32' else unquote(parsed.path)) if parsed.scheme else root / '.dart_tool' / unquote(uri)
            record = summary['real_dependency_packages'][name]
            check(name + '_real_dependency', resolved.resolve() == target.resolve() == Path(record['resolved']).resolve() and target.is_dir() and record['exists'] is True and record['rootUri'] == uri)
    section('dependencies', dependencies)

    def scripts():
        details['script_binding'] = 'unavailable'
        details['verifier_sha256'] = sha(Path(__file__).read_bytes())
        paths = list(SCRIPT_PATHS) + [run.relative_to(root).as_posix() + '/flutter-analyze.sh',
                                     run.relative_to(root).as_posix() + '_verify.py']
        current = {name: sha(safe_path(root, name).read_bytes()) for name in paths}
        details['script_current_sha256'] = current
        before_path, after_path = safe_path(run, 'scripts-before.json'), safe_path(run, 'scripts-after.json')
        if before_path.exists() or after_path.exists():
            # An incomplete dedicated record must not be hidden by a legacy fallback.
            before, after = hash_map(load(before_path)), hash_map(load(after_path))
            check('script_recorded_exact_scope', set(before) == set(after) == set(current))
            details['script_binding_source'] = 'scripts-before/after.json'
        else:
            def legacy(phase):
                raw = hash_map(load(safe_path(run, 'round68-evidence-' + phase + '.json')))
                normalized = {k.replace('\\', '/'): value for k, value in raw.items()}
                if len(normalized) != len(raw):
                    raise ValueError('ambiguous legacy paths')
                return normalized
            before_all, after_all = legacy('before'), legacy('after')
            if not set(current) <= set(before_all) or not set(current) <= set(after_all):
                details['script_binding'] = 'not_recorded'
                result['limitations'].append('Complete script pre-run hashes were not recorded; current hashes do not prove historical script identity.')
                return
            before = {name: before_all[name] for name in current}
            after = {name: after_all[name] for name in current}
            details['script_binding_source'] = 'round68-evidence-before/after.json'
        check('script_recorded_before_after_current', before == after == current)
        details['script_binding'] = 'verified' if before == after == current else 'mismatch'
    section('scripts', scripts)
    if require_script_binding:
        check('script_binding_required', details.get('script_binding') == 'verified')
    result['verification_level'] = ('full_verified' if details.get('script_binding') == 'verified' else 'partial_verified') if checks and all(checks.values()) and not errors else 'failed'
    result['failed_checks'] = [name for name, passed in checks.items() if not passed]
    result['all_passed'] = bool(checks) and all(checks.values()) and not errors
    result['status'] = 'passed' if result['all_passed'] else 'failed'
    result['exit'] = 0 if result['all_passed'] else 1
    return result


class UsageError(ValueError):
    pass


class JsonArgumentParser(argparse.ArgumentParser):
    def error(self, message):
        # argparse normally prints raw argument values and exits without a JSON report.
        raise UsageError('invalid arguments')


def main(argv=None):
    parser = JsonArgumentParser(description=__doc__)
    parser.add_argument('run', type=Path, help='existing evidence directory')
    parser.add_argument('--require-script-binding', action='store_true', help='fail unless all four scripts have complete matching pre/post hashes')
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--exclude-runtime-test', action='append', default=[], metavar='test/NAME_test.dart',
                        help='exclude an existing exact runtime test path from the Dart mirror; real analysis coverage is still required (repeatable)')
    try:
        args = parser.parse_args(argv)
        report = verify(args.run, args.root, require_script_binding=args.require_script_binding,
                        runtime_test_exclusions=args.exclude_runtime_test)
    except UsageError:
        report = {'schema_version': 1, 'status': 'failed', 'exit': 2, 'all_passed': False,
                  'errors': [{'section': 'arguments', 'code': 'invalid_arguments'}]}
    except Exception as exc:
        report = {'schema_version': 1, 'status': 'failed', 'exit': 1, 'all_passed': False,
                  'errors': [{'section': 'verifier', 'code': 'unreadable_or_invalid_evidence',
                              'exception_type': type(exc).__name__}]}
    print(json.dumps(report, indent=2, ensure_ascii=True))
    return report['exit']


if __name__ == '__main__':
    sys.exit(main())
