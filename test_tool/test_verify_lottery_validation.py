"""Synthetic evidence only; no Dart/Flutter/network or real run readback."""
import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import sys
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / 'tool/verify_lottery_validation.py'
SPEC = importlib.util.spec_from_file_location('lottery_verifier', SCRIPT)
v = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(v)


class VerifierTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.run = self.root / '.validation/synthetic-full'
        self.run.mkdir(parents=True)
        source = {
            'lib/models_new/live/lottery.dart': 'class Lottery {}\n',
            'lib/utils/accounts/selection.dart': 'class Selection {}\n',
            'test/lottery_test.dart': "import 'package:flutter_test/flutter_test.dart';\n",
            'test/account_selection_test.dart': '// selection\n',
            'test/live_lottery_http_test.dart': '// excluded runtime\n',
            'test/lottery_dispatch_guard_test.dart': '// excluded runtime\n',
            'test/lottery_assistant_widget_test.dart': "import 'package:hive_ce/hive.dart';\n// testWidgets real page\n",
        }
        for name, text in source.items():
            self.put(name, text)
        self.put('tool/prepare_lottery_validation.py', "raise RuntimeError('NEVER EXECUTE')\nfor name in ('lottery.dart',):\n    pass\nfor name in ('lottery_test.dart', 'account_selection_test.dart'):\n    pass\n")
        self.put('tool/run_lottery_flutter_validation.sh', 'exit 99\n')
        self.put('.validation/synthetic-full_verify.py', "raise RuntimeError('NEVER EXECUTE')\n")
        expected = set(source) - v.EXCLUDED
        for name in expected:
            text = source[name].replace('package:flutter_test/flutter_test.dart', 'package:test/test.dart') if name.startswith('test/') else source[name]
            self.put('.validation/synthetic-full/models/' + name, text)
        shell = ['#!/usr/bin/env bash', 'set -euo pipefail',
                 'cd "$(dirname "$0")/../.."',
                 'validation_root="$(cygpath -m "$PWD/.validation")"',
                 'export APPDATA="$validation_root/synthetic-full/user-data"',
                 'export LOCALAPPDATA="$validation_root/synthetic-full/local-data"',
                 'export TEMP="$validation_root/synthetic-full/tmp"',
                 'export TMP="$validation_root/synthetic-full/tmp"',
                 'export PUB_CACHE="$validation_root/pub-cache"',
                 '"$validation_root/flutter/bin/flutter" --version',
                 '"$validation_root/flutter/bin/cache/dart-sdk/bin/dart.exe" analyze ' + ' '.join(sorted(source))]
        self.put('.validation/synthetic-full/flutter-analyze.sh', '\n'.join(shell) + '\n')
        config = {'packages': []}
        packages = {}
        for name, path in {'PiliPlus': self.root, 'flutter': self.root / '.validation/flutter/packages/flutter', 'flutter_test': self.root / '.validation/flutter/packages/flutter_test'}.items():
            path.mkdir(parents=True, exist_ok=True)
            uri = path.as_uri()
            config['packages'].append({'name': name, 'rootUri': uri})
            packages[name] = {'rootUri': uri, 'resolved': str(path), 'exists': True}
        self.put('.dart_tool/package_config.json', json.dumps(config))
        protected_names = ('pubspec.yaml', 'pubspec.lock', '.dart_tool/package_config.json',
                           'ios/Runner/AppDelegate.swift', 'macos/Runner/MainFlutterWindow.swift',
                           'android/app/src/main/kotlin/com/example/pilinara/LotteryNotifications.kt',
                           'lib/http/live_lottery.dart', 'lib/http/lottery_dispatch_guard.dart')
        for name in protected_names:
            if not (self.root / name).exists():
                self.put(name, '// protected\n')
        protected = {name: v.sha((self.root / name).read_bytes()) for name in protected_names}
        self.put('.validation/old-failure.json', '{"all_passed": false}')
        old = {'.validation\\old-failure.json': v.sha((self.root / '.validation/old-failure.json').read_bytes())}
        current = {**v.files(self.root, 'lib'), **v.files(self.root, 'test')}
        mirrored = {name: v.sha((self.run / 'models' / name).read_bytes()) for name in expected}
        mirror = {'hashes': mirrored, 'aggregate': v.aggregate(mirrored), 'counts': {'lib': 2, 'test': 2}, 'mismatches': [], 'required_present': True}
        self.summary = {'status': 'passed', 'exit': 0, 'source_file_count': len(current),
                        'source_before_aggregate': v.aggregate(current), 'source_after_aggregate': v.aggregate(current),
                        'protected_paths_before': protected, 'protected_paths_after': protected,
                        'package_config_sha256_before': protected['.dart_tool/package_config.json'],
                        'package_config_sha256_after': protected['.dart_tool/package_config.json'],
                        'mirror_before': copy.deepcopy(mirror), 'mirror_after': copy.deepcopy(mirror),
                        'real_dependency_packages': packages, 'steps': [],
                        'severity': {}, 'test_pass_count': 2, 'test_last_progress_pass_count': 2, 'all_tests_passed': True}
        for key in ('source_unchanged', 'protected_paths_unchanged', 'round68_evidence_unchanged', 'mirror_unchanged', 'mirror_matches_source'):
            self.summary[key] = True
        for group, manifest in [('source', current), ('protected', protected), ('round68-evidence', old)]:
            for phase in ('before', 'after'):
                self.dump(group + '-' + phase + '.json', manifest)
        for label in v.LABELS:
            command = ['dart', '--version']
            body = 'version synthetic\n'
            cwd = self.root
            if label in ('models', 'model-analyze', 'model-pub-get'):
                cwd = self.run / 'models'
            if label == 'models':
                command = ['dart', 'test', '--reporter', 'expanded']
                body = '00:00 +1: synthetic\n00:00 +2: All tests passed!\n'
            elif label == 'model-analyze':
                command = ['dart', 'analyze']
                body = ' info - synthetic - rule\n1 issue found.\n'
            elif label == 'flutter-analyze':
                command = ['bash', str(self.run / 'flutter-analyze.sh')]
                body = 'No issues found!\n'
            model_dart = str(self.root / '.validation/sdk/dart-sdk/bin/dart.exe')
            flutter_dart = str(self.root / '.validation/flutter/bin/cache/dart-sdk/bin/dart.exe')
            command = {'prepare': [sys.executable, 'tool/prepare_lottery_validation.py'],
                       'model-version': [model_dart, '--version'],
                       'flutter-dart-version': [flutter_dart, '--version'],
                       'model-pub-get': [model_dart, 'pub', 'get', '--offline'],
                       'models': [model_dart, 'test', '--reporter', 'expanded'],
                       'model-analyze': [model_dart, 'analyze'],
                       'flutter-analyze': ['bash', str(self.run / 'flutter-analyze.sh')]}[label]
            data = ('COMMAND ' + json.dumps(command) + '\nCWD ' + str(cwd) + '\n' + body + '\nEXIT 0\n').encode()
            (self.run / (label + '.log')).write_bytes(data)
            self.summary['steps'].append({'label': label, 'command': command, 'cwd': str(cwd), 'log': str(self.run / (label + '.log')), 'exit': 0, 'sha256': v.sha(data)})
            if label in ('models', 'model-analyze', 'flutter-analyze'):
                self.summary['severity'][label] = {'error': 0, 'warning': 0, 'info': int(label == 'model-analyze')}
        self.save()

    def put(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')

    def dump(self, name, value):
        (self.run / name).write_text(json.dumps(value), encoding='utf-8')

    def save(self):
        self.dump('summary.json', self.summary)

    def verify(self):
        return v.verify(self.run, self.root)

    def assertFailed(self):
        result = self.verify()
        self.assertFalse(result['all_passed'], result)
        self.assertEqual((result['status'], result['exit']), ('failed', 1))
        return result

    def rewrite_log(self, label, transform):
        path = self.run / (label + '.log')
        path.write_bytes(transform(path.read_bytes()))
        next(s for s in self.summary['steps'] if s['label'] == label)['sha256'] = v.sha(path.read_bytes())
        self.save()

    def test_valid_legacy_and_read_only(self):
        before = {p: (p.read_bytes(), p.stat().st_mtime_ns) for p in self.root.rglob('*') if p.is_file()}
        report = self.verify()
        self.assertTrue(report['all_passed'], report)
        self.assertEqual(report['details']['script_binding'], 'not_recorded')
        self.assertTrue(report['limitations'])
        self.assertEqual(report['scope']['flutter_runtime_tests'], 'not_executed')
        self.assertEqual(before, {p: (p.read_bytes(), p.stat().st_mtime_ns) for p in self.root.rglob('*') if p.is_file()})

    def test_missing_mirror_hidden_from_both_manifests(self):
        name = 'test/lottery_test.dart'
        (self.run / 'models' / name).unlink()
        for phase in ('before', 'after'):
            mirror = self.summary['mirror_' + phase]
            del mirror['hashes'][name]
            mirror['aggregate'] = v.aggregate(mirror['hashes'])
            mirror['counts']['test'] -= 1
        self.save()
        report = self.assertFailed()
        self.assertIn(name, report['details']['mirror_missing'])

    def test_new_source_omitted_by_preparer(self):
        self.put('lib/models_new/live/lottery_added.dart', '// omitted')
        self.assertFalse(self.assertFailed()['checks']['prepare_exact_source_scope'])

    def refresh_source_evidence(self):
        current = {**v.files(self.root, 'lib'), **v.files(self.root, 'test')}
        for phase in ('before', 'after'):
            self.dump('source-' + phase + '.json', current)
            self.summary['source_' + phase + '_aggregate'] = v.aggregate(current)
        self.summary['source_file_count'] = len(current)
        self.save()

    def add_runtime_test(self):
        name = 'test/lottery_assistant_storage_failure_widget_test.dart'
        self.put(name, "import 'package:hive_ce/hive.dart';\n// real Flutter binding\n")
        path = self.run / 'flutter-analyze.sh'
        path.write_text(path.read_text().rstrip() + ' ' + name + '\n')
        self.refresh_source_evidence()
        return name

    def test_widget_is_analysis_only_and_reported_in_scope(self):
        report = self.verify()
        self.assertTrue(report['all_passed'], report)
        name = 'test/lottery_assistant_widget_test.dart'
        self.assertNotIn(name, v.expected_paths(self.root))
        self.assertIn(name, report['scope']['runtime_test_exclusions'])
        self.assertEqual(report['details']['mirror_counts']['test'], 2)
        self.assertEqual(report['scope']['real_dependencies'], 'static_analysis_only')
        self.assertEqual(report['scope']['flutter_runtime_tests'], 'not_executed')
        path = self.run / 'flutter-analyze.sh'
        path.write_text(path.read_text().replace(name, ''))
        self.assertFalse(self.assertFailed()['checks']['real_analysis_covers_model_and_excluded'])

    def test_absent_default_widget_does_not_expand_historical_scope(self):
        name = 'test/lottery_assistant_widget_test.dart'
        (self.root / name).unlink()
        path = self.run / 'flutter-analyze.sh'
        path.write_text(path.read_text().replace(name, ''))
        self.refresh_source_evidence()
        report = self.verify()
        self.assertTrue(report['all_passed'], report)
        self.assertNotIn(name, report['scope']['runtime_test_exclusions'])

    def test_new_runtime_test_requires_explicit_exclusion(self):
        name = self.add_runtime_test()
        report = self.assertFailed()
        self.assertFalse(report['checks']['prepare_exact_source_scope'])
        self.assertIn(name, report['details']['mirror_missing'])
        report = v.verify(self.run, self.root, runtime_test_exclusions=[name])
        self.assertTrue(report['all_passed'], report)
        self.assertIn(name, report['scope']['runtime_test_exclusions'])
        self.assertEqual(report['details']['model_test_count'], 2)

    def test_explicit_runtime_test_still_requires_real_analysis(self):
        name = self.add_runtime_test()
        path = self.run / 'flutter-analyze.sh'
        path.write_text(path.read_text().replace(name, ''))
        report = v.verify(self.run, self.root, runtime_test_exclusions=[name])
        self.assertFalse(report['all_passed'])
        self.assertFalse(report['checks']['real_analysis_covers_model_and_excluded'])

    def test_runtime_exclusions_reject_unknown_noncanonical_and_library_paths(self):
        for name in ('test/lottery_unknown_test.dart', 'test/lottery*_test.dart',
                     './test/lottery_test.dart', 'test/../test/lottery_test.dart',
                     'lib/models_new/live/lottery.dart', '../lottery_test.dart'):
            with self.subTest(name=name):
                report = v.verify(self.run, self.root, runtime_test_exclusions=[name])
                self.assertFalse(report['all_passed'])
                self.assertFalse(report['checks']['mirror'])
        self.assertFalse(v.verify(self.run, self.root, runtime_test_exclusions='test/lottery_test.dart')['all_passed'])

    def test_exclusion_does_not_hide_missing_or_unknown_models(self):
        name = self.add_runtime_test()
        self.put('lib/models_new/live/lottery_added.dart', '// unknown model\n')
        report = v.verify(self.run, self.root, runtime_test_exclusions=[name])
        self.assertFalse(report['all_passed'])
        self.assertFalse(report['checks']['prepare_exact_source_scope'])
        self.assertIn('lib/models_new/live/lottery_added.dart', report['details']['mirror_missing'])

    def test_runtime_test_in_mirror_or_prepare_is_rejected(self):
        name = self.add_runtime_test()
        self.put('.validation/synthetic-full/models/' + name, '// not a pure model\n')
        report = v.verify(self.run, self.root, runtime_test_exclusions=[name])
        self.assertFalse(report['checks']['mirror_exact_source_scope'])
        self.assertIn(name, report['details']['mirror_extra'])
        path = self.root / 'tool/prepare_lottery_validation.py'
        path.write_text(path.read_text().replace("'lottery_test.dart',", "'lottery_assistant_storage_failure_widget_test.dart', 'lottery_test.dart',"))
        report = v.verify(self.run, self.root, runtime_test_exclusions=[name])
        self.assertFalse(report['checks']['prepare_exact_source_scope'])

    def test_explicit_exclusion_keeps_other_unknown_test_required(self):
        name = self.add_runtime_test()
        other = 'test/lottery_new_model_test.dart'
        self.put(other, '// unknown model test\n')
        report = v.verify(self.run, self.root, runtime_test_exclusions=[name])
        self.assertFalse(report['all_passed'])
        self.assertIn(other, report['details']['mirror_missing'])

    def test_cli_runtime_exclusion(self):
        name = self.add_runtime_test()
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            code = v.main([str(self.run), '--root', str(self.root), '--exclude-runtime-test', name])
        self.assertEqual(code, 0)
        self.assertIn(name, json.loads(stdout.getvalue())['scope']['runtime_test_exclusions'])

    def test_extra_mirror(self):
        self.put('.validation/synthetic-full/models/test/unexpected.dart', '// extra')
        self.assertFalse(self.assertFailed()['checks']['mirror_exact_source_scope'])

    def test_mirror_content_changed(self):
        self.put('.validation/synthetic-full/models/test/lottery_test.dart', '// changed')
        self.assertFalse(self.assertFailed()['checks']['mirror_normalized_current_source'])

    def test_source_changed(self):
        self.put('lib/models_new/live/lottery.dart', '// changed')
        self.assertFalse(self.assertFailed()['checks']['source_before_after_current'])

    def test_original_failure_changed(self):
        self.put('.validation/old-failure.json', '{"all_passed": true}')
        self.assertFalse(self.assertFailed()['checks']['round68-evidence_before_after_current'])

    def test_crlf_and_trailing_blank_lines(self):
        self.rewrite_log('models', lambda b: b.replace(b'\n', b'\r\n') + b'\r\n')
        self.assertTrue(self.verify()['all_passed'])

    def test_nonzero_or_missing_or_duplicate_exit(self):
        original = (self.run / 'models.log').read_bytes()
        for altered in (original.replace(b'EXIT 0', b'EXIT 1'), original.replace(b'EXIT 0', b''), original + b'EXIT 0\n'):
            self.rewrite_log('models', lambda b, altered=altered: altered)
            self.assertFalse(self.assertFailed()['checks']['models_exit'])

    def test_wrong_test_count(self):
        self.summary['test_pass_count'] = 975
        self.save()
        self.assertFalse(self.assertFailed()['checks']['models_count'])

    def test_log_hash_mismatch(self):
        with (self.run / 'models.log').open('ab') as stream:
            stream.write(b'\n')
        self.assertFalse(self.assertFailed()['checks']['models_log_hash'])

    def test_header_disagrees(self):
        self.rewrite_log('models', lambda b: b.replace(b'CWD ', b'CWD wrong'))
        self.assertFalse(self.assertFailed()['checks']['models_header'])

    def test_duplicate_and_missing_steps(self):
        self.summary['steps'][-1] = copy.deepcopy(self.summary['steps'][0])
        self.save()
        self.assertFalse(self.assertFailed()['checks']['steps_exactly_once'])

    def test_analyzer_counts_and_completion(self):
        self.rewrite_log('model-analyze', lambda b: b.replace(b'1 issue found.', b'2 issues found.'))
        self.assertFalse(self.assertFailed()['checks']['model-analyze_complete'])

    def test_analyzer_warning(self):
        self.rewrite_log('flutter-analyze', lambda b: b.replace(b'No issues found!', b' warning - synthetic - rule\n1 issue found.'))
        self.summary['severity']['flutter-analyze']['warning'] = 1
        self.save()
        self.assertFalse(self.assertFailed()['checks']['flutter-analyze_severity'])

    def test_excluded_tests_must_remain_in_real_analysis(self):
        path = self.run / 'flutter-analyze.sh'
        path.write_text(path.read_text().replace('test/live_lottery_http_test.dart', ''))
        self.assertFalse(self.assertFailed()['checks']['real_analysis_covers_model_and_excluded'])

    def test_recorded_binding_and_drift(self):
        paths = list(v.SCRIPT_PATHS) + ['.validation/synthetic-full/flutter-analyze.sh', '.validation/synthetic-full_verify.py']
        hashes = {p: v.sha((self.root / p).read_bytes()) for p in paths}
        self.dump('scripts-before.json', hashes)
        self.dump('scripts-after.json', hashes)
        self.assertEqual(self.verify()['details']['script_binding'], 'verified')
        self.put('tool/run_lottery_flutter_validation.sh', 'exit 98\n')
        self.assertFalse(self.assertFailed()['checks']['script_recorded_before_after_current'])

    def bind_scripts(self):
        rel = self.run.relative_to(self.root).as_posix()
        paths = list(v.SCRIPT_PATHS) + [rel + '/flutter-analyze.sh', rel + '_verify.py']
        hashes = {p: v.sha((self.root / p).read_bytes()) for p in paths}
        self.dump('scripts-before.json', hashes)
        self.dump('scripts-after.json', hashes)

    def test_strict_wrong_run_layout_rejected(self):
        old = self.run
        self.run = self.root / 'evidence/deep/synthetic-full'
        self.run.parent.mkdir(parents=True)
        old.rename(self.run)
        (self.run.parent / 'synthetic-full_verify.py').write_text('// not executed\n')
        for step in self.summary['steps']:
            for key in ('cwd', 'log'):
                step[key] = step[key].replace(str(old), str(self.run))
            step['command'] = [arg.replace(str(old), str(self.run)) for arg in step['command']]
            path = self.run / (step['label'] + '.log')
            lines = path.read_text().splitlines()
            lines[0] = 'COMMAND ' + json.dumps(step['command'])
            lines[1] = 'CWD ' + step['cwd']
            data = ('\n'.join(lines) + '\n').encode()
            path.write_bytes(data)
            step['sha256'] = v.sha(data)
        self.save()
        self.bind_scripts()
        report = v.verify(self.run, self.root, require_script_binding=True)
        self.assertEqual(report['verification_level'], 'failed')
        self.assertEqual(report['failed_checks'], ['run_layout'])
        self.assertEqual(report['errors'], [])

    def test_strict_steps_order_rejected(self):
        self.summary['steps'].reverse()
        self.save()
        self.bind_scripts()
        report = v.verify(self.run, self.root, require_script_binding=True)
        self.assertEqual(report['verification_level'], 'failed')
        self.assertEqual(report['failed_checks'], ['steps_order'])

    def test_strict_success_must_be_terminal_runner_state(self):
        self.rewrite_log('models', lambda b: b.replace(
            b'All tests passed!\n',
            b'All tests passed!\n00:01 +2: loading test/lottery_test.dart\n'))
        self.bind_scripts()
        report = v.verify(self.run, self.root, require_script_binding=True)
        self.assertEqual(report['verification_level'], 'failed')
        self.assertEqual(report['failed_checks'], ['models_success_terminal'])

    def test_partial_script_binding_is_failure(self):
        self.dump('scripts-before.json', {'tool/prepare_lottery_validation.py': '0' * 64})
        self.assertFailed()

    def test_missing_files_structured_and_other_sections_continue(self):
        (self.run / 'source-after.json').unlink()
        (self.run / 'models.log').unlink()
        report = self.assertFailed()
        self.assertTrue(report['checks']['protected_before_after_current'])
        self.assertEqual({e['section'] for e in report['errors']}, {'source', 'log_models'})

    def test_unreadable_file_redacts_exception_message(self):
        original = Path.read_bytes
        def read(path):
            if path == self.run / 'models.log':
                raise PermissionError('SECRET_TOKEN_DO_NOT_EMIT')
            return original(path)
        with mock.patch.object(Path, 'read_bytes', read):
            report = self.assertFailed()
        self.assertNotIn('SECRET_TOKEN_DO_NOT_EMIT', json.dumps(report))
        self.assertIn('PermissionError', json.dumps(report))

    def test_malformed_summary_and_duplicate_json_keys(self):
        for text in ('not json SECRET', '{"status":"passed","status":"failed"}'):
            (self.run / 'summary.json').write_text(text)
            report = self.assertFailed()
            self.assertNotIn('SECRET', json.dumps(report))

    def test_summary_exception_stays_failed_without_exposing_text(self):
        self.summary['exception'] = 'SECRET_EXCEPTION'
        self.save()
        self.assertNotIn('SECRET_EXCEPTION', json.dumps(self.assertFailed()))

    def test_path_traversal_not_opened(self):
        self.dump('round68-evidence-before.json', {'../SECRET': '0' * 64})
        report = self.assertFailed()
        self.assertTrue(any(e['section'] == 'round68-evidence' for e in report['errors']))

    def test_dependency_identity_mismatch(self):
        self.summary['real_dependency_packages']['flutter']['resolved'] = str(self.root)
        self.save()
        self.assertFalse(self.assertFailed()['checks']['flutter_real_dependency'])

    def record_legacy_scripts(self):
        paths = list(v.SCRIPT_PATHS) + ['.validation/synthetic-full/flutter-analyze.sh', '.validation/synthetic-full_verify.py']
        for phase in ('before', 'after'):
            path = self.run / ('round68-evidence-' + phase + '.json')
            manifest = json.loads(path.read_text())
            manifest.update({p.replace('/', '\\'): v.sha((self.root / p).read_bytes()) for p in paths})
            path.write_text(json.dumps(manifest))

    def test_legacy_binding_complete_maps_and_drift(self):
        self.record_legacy_scripts()
        report = self.verify()
        self.assertTrue(report['all_passed'], report)
        self.assertEqual(report['details']['script_binding'], 'verified')
        self.assertEqual(report['details']['script_binding_source'], 'round68-evidence-before/after.json')
        self.put('tool/run_lottery_flutter_validation.sh', 'exit 97\n')
        self.assertEqual(self.assertFailed()['details']['script_binding'], 'mismatch')

    def test_partial_dedicated_cannot_hide_behind_complete_legacy(self):
        self.record_legacy_scripts()
        self.dump('scripts-before.json', {'tool/prepare_lottery_validation.py': '0' * 64})
        self.assertFailed()

    def test_cli_bad_arguments_are_sanitized_json(self):
        for arguments in ([], ['--unknown=SECRET'], [str(self.run), '--root']):
            stdout, stderr = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = v.main(arguments)
            self.assertEqual(code, 2)
            self.assertEqual(json.loads(stdout.getvalue())['errors'][0]['code'], 'invalid_arguments')
            self.assertNotIn('SECRET', stdout.getvalue())
            self.assertEqual(stderr.getvalue(), '')

    def test_analyzer_comments_are_not_coverage(self):
        path = self.run / 'flutter-analyze.sh'
        text = path.read_text().replace('test/live_lottery_http_test.dart', '')
        path.write_text(text + '\n# test/live_lottery_http_test.dart\n')
        self.assertFailed()

    def test_strict_binding_and_verification_level(self):
        self.assertEqual(self.verify()['verification_level'], 'partial_verified')
        self.assertFalse(v.verify(self.run, self.root, require_script_binding=True)['all_passed'])
        self.record_legacy_scripts()
        report = v.verify(self.run, self.root, require_script_binding=True)
        self.assertTrue(report['all_passed'], report)
        self.assertEqual(report['verification_level'], 'full_verified')

    def test_failed_test_body_cannot_hide_behind_success(self):
        original = (self.run / 'models.log').read_bytes()
        for marker in (b'00:00 +1 -1: synthetic [E]\n', b'Some tests failed.\n', b'Failed to load test.dart\n'):
            self.rewrite_log('models', lambda b, marker=marker: original.replace(b'\nEXIT 0', b'\n' + marker + b'\nEXIT 0'))
            self.assertFalse(self.assertFailed()['checks']['models_no_failure_markers'])

    def test_success_text_inside_name_is_not_completion(self):
        self.rewrite_log('models', lambda b: b.replace(b'00:00 +2: All tests passed!', b'00:00 +2: test.dart: name includes +2: All tests passed!'))
        self.assertFalse(self.assertFailed()['checks']['models_count'])

    def test_commands_are_bound_even_if_log_header_and_hash_agree(self):
        originals = copy.deepcopy(self.summary['steps'])
        for label in v.LABELS:
            self.summary['steps'] = copy.deepcopy(originals)
            row = next(s for s in self.summary['steps'] if s['label'] == label)
            path = self.run / (label + '.log')
            original = path.read_bytes()
            row['command'] = ['dart', '--version']
            data = ('COMMAND ' + json.dumps(row['command']) + '\n').encode() + original.split(b'\n', 1)[1]
            path.write_bytes(data)
            row['sha256'] = v.sha(data)
            self.save()
            self.assertFalse(self.assertFailed()['checks'][label + '_command'])
            path.write_bytes(original)

    def test_conditional_or_masked_shell_is_rejected(self):
        path = self.run / 'flutter-analyze.sh'
        original = path.read_text()
        prefix, command = original.rsplit('\n', 2)[:2]
        for altered in (prefix + '\nexit 0\n' + command + '\n',
                        prefix + '\nif false; then\n' + command + '\nfi\n',
                        original.rstrip() + ' || true\n'):
            path.write_text(altered)
            self.assertFailed()

    def test_unreadable_source_directory_does_not_silently_skip(self):
        original = Path.iterdir
        def entries(path):
            if path == self.root / 'lib/models_new':
                raise PermissionError('SECRET_DIRECTORY')
            return original(path)
        with mock.patch.object(Path, 'iterdir', entries):
            report = self.assertFailed()
        self.assertFalse(report['checks']['source'])
        self.assertNotIn('SECRET_DIRECTORY', json.dumps(report))

    def test_missing_pass_marker_cannot_use_summary_success(self):
        self.rewrite_log('models', lambda b: b.replace(b'All tests passed!', b'incomplete'))
        self.assertFalse(self.assertFailed()['checks']['models_count'])

    def test_contradictory_or_duplicate_analyzer_summaries_fail(self):
        original = (self.run / 'flutter-analyze.log').read_bytes()
        for marker in (b'No issues found!\n2 issues found.',
                       b'2 issues found.\nNo issues found!',
                       b'No issues found!\nNo issues found!',
                       b'test name contains No issues found!'):
            with self.subTest(marker=marker):
                self.rewrite_log('flutter-analyze', lambda b: original.replace(b'No issues found!', marker))
                self.assertFalse(self.assertFailed()['checks']['flutter-analyze_complete'])

    def test_successful_test_names_may_contain_failure_words(self):
        original = (self.run / 'models.log').read_bytes()
        for name in (b'rejects Failed to load input', b'rejects Some tests failed',
                     b'parses [E] marker', b'parses +1 -1 status'):
            with self.subTest(name=name):
                self.rewrite_log('models', lambda b: original.replace(b'+1: synthetic', b'+1: test.dart: ' + name))
                self.assertTrue(self.verify()['all_passed'])

    def test_single_quoted_analyzer_executable_is_rejected(self):
        path = self.run / 'flutter-analyze.sh'
        token = '$validation_root/flutter/bin/cache/dart-sdk/bin/dart.exe'
        path.write_text(path.read_text().replace('"' + token + '"', "'" + token + "'"))
        self.assertFailed()

    def test_empty_manifests_never_pass(self):
        self.dump('protected-before.json', {})
        self.assertFailed()

    def test_cli_missing_run_returns_json_without_traceback(self):
        stdout, stderr = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = v.main([str(self.root / 'absent'), '--root', str(self.root)])
        self.assertEqual(code, 1)
        self.assertFalse(json.loads(stdout.getvalue())['all_passed'])
        self.assertEqual(stderr.getvalue(), '')


if __name__ == '__main__':
    unittest.main()
