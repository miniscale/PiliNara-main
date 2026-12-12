"""Synthetic, self-contained offline tests; never opens user samples."""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / 'tool' / 'inspect_lottery_sample.py'
SPEC = importlib.util.spec_from_file_location('offline_sample_inspector', SCRIPT)
inspector = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inspector)


def inspect(value, **limits):
    return inspector.inspect_bytes(json.dumps(value, ensure_ascii=False).encode(), **limits)


def field(report, path):
    return next(item for item in report['fields'] if item['path'] == path)


def group(report, scope, name):
    return next(item for item in report['alias_groups']
                if item['scope_path'] == scope and item['group'] == name)


class InspectionTests(unittest.TestCase):
    def test_envelope_lottery_and_hash(self):
        raw = b'{"code":0,"data":{"require_type":3,"require_value":3,"lot_status":2}}'
        report = inspector.inspect_bytes(raw)
        self.assertTrue(report['ok'])
        self.assertEqual(report['notice'], '历史样本，只读，资格未知')
        self.assertEqual(report['format'], 'envelope')
        self.assertEqual(report['sample_sha256'], hashlib.sha256(raw).hexdigest())
        self.assertEqual(field(report, '/data/require_value')['value'], 3)
        self.assertEqual(field(report, '/data/lot_status')['value'], 2)
        self.assertFalse(field(report, '/data/requireType')['present'])

    def test_bare_data_and_safe_text(self):
        report = inspect({'requireType': 2, 'requireValue': 5,
                          'require_text': 'private description', 'requireText': 'other text'})
        self.assertTrue(report['ok'])
        self.assertEqual(report['format'], 'bare_data')
        self.assertEqual(field(report, '/requireType')['value'], 2)
        self.assertEqual(field(report, '/require_text')['length'], 19)
        self.assertNotIn('value', field(report, '/require_text'))
        self.assertTrue(group(report, '', 'requirement_text')['conflict'])

    def test_red_packet_list(self):
        report = inspect({'code': 0, 'data': {'is_fansclub': True, 'list': [
            {'rp_type': 4, 'intimacy_desc': 'synthetic description', 'user_status': 1},
            {'rp_type': 0, 'user_status': 2}]}})
        self.assertTrue(report['ok'])
        self.assertEqual(field(report, '/data/list/0/rp_type')['value'], 4)
        self.assertEqual(field(report, '/data/list/1/user_status')['value'], 2)
        self.assertEqual(group(report, '/data/list/0', 'viewer_fansclub')['paths'],
                         ['/data/is_fansclub'])

    def test_direct_and_enveloped_list(self):
        for root, prefix in (([{'rp_type': 4}], '/0'),
                             ({'code': 0, 'data': [{'rp_type': 4}]}, '/data/0')):
            report = inspect(root)
            self.assertTrue(report['ok'])
            self.assertEqual(field(report, prefix + '/rp_type')['value'], 4)

    def test_envelope_numeric_zero_includes_float_excludes_boolean(self):
        for code in (0, 0.0, -0.0):
            self.assertTrue(inspect({'code': code, 'data': {}})['ok'])
        for code in (False, True, '0', '0.0'):
            self.assertEqual(inspect({'code': code, 'data': {}})['error'],
                             'invalid_envelope')

    def test_bad_envelopes_never_use_embedded_data(self):
        invalid = [{'code': code, 'data': {'require_type': 3}}
                   for code in (1, -1, True, False, '0', None)]
        invalid += [{'code': 0}, {'data': {}}, {'code': 0, 'data': None}]
        for root in invalid:
            report = inspect(root)
            self.assertFalse(report['ok'])
            self.assertEqual(report['format'], 'envelope')
            self.assertEqual(report['error'], 'invalid_envelope')
            self.assertEqual(report['fields'], [])

    def test_normalized_aliases_and_invalid_sticky_state(self):
        for a, b in ((1, '1'), (1.0, ' 01 '), (9007199254740991, '9007199254740991')):
            report = inspect({'require_type': a, 'requireType': b})
            entry = group(report, '', 'requirement_type')
            self.assertEqual(entry['state'], 'valid')
            self.assertTrue(entry['raw_conflict'])
            self.assertFalse(entry['conflict'])
            self.assertNotIn('value', field(report, '/requireType'))
        report = inspect({'require_type': 2, 'requireType': 3,
                          'require_value': 1, 'requireValue': True})
        self.assertTrue(group(report, '', 'requirement_type')['conflict'])
        entry = group(report, '', 'requirement_value')
        self.assertEqual(entry['state'], 'invalid')
        self.assertFalse(entry['conflict'])
        self.assertTrue(entry['raw_conflict'])
        self.assertEqual(group(inspect({}), '', 'requirement_type')['state'], 'missing')

    def test_raw_invalid_nested_conflict_remains_separate(self):
        report = inspect({'require_type': {'x': [True]}, 'requireType': {'x': [1]}})
        entry = group(report, '', 'requirement_type')
        self.assertTrue(entry['raw_conflict'])
        self.assertFalse(entry['conflict'])
        self.assertTrue(entry['invalid'])

    def test_identifier_aliases_redacted_and_normalized(self):
        report = inspect({'id': 987654321, 'lot_id': '987654321',
                          'lottery_id': 987654322, 'lotteryId': 'private-identifier',
                          'gift_id': 987654323})
        entry = group(report, '', 'identifier')
        self.assertTrue(entry['conflict'])
        self.assertTrue(entry['invalid'])
        for key in inspector.ID_FIELDS + ('gift_id',):
            self.assertNotIn('value', field(report, '/' + key))
        for value in ('private-identifier', '987654321', '987654322', '987654323'):
            self.assertNotIn(value, json.dumps(report))
        for value in (0, -1, 1.0, ' 1 ', '', 'name', '9007199254740992'):
            self.assertEqual(field(inspect({'id': value}), '/id')['state'], 'invalid')

    def test_known_containers_and_lot_info_list(self):
        root = {'requireType': 5}
        for key in ('lot_info', 'info', 'lottery_info', 'lottery', 'anchor', 'data'):
            root = {key: root}
        root['code'] = 0
        report = inspect(root)
        self.assertTrue(report['ok'])
        path = '/data/anchor/lottery/lottery_info/info/lot_info/requireType'
        self.assertEqual(field(report, path)['value'], 5)
        for key in ('items', 'lot_info', 'list'):
            report = inspect({key: [{'status': 2}]})
            self.assertEqual(field(report, '/' + key + '/0/status')['value'], 2)

    def test_viewer_only_ancestors_and_normalized_boolean(self):
        report = inspect({'list': [
            {'viewer_is_fansclub': True, 'lottery': {'rp_type': 4}}, {'rp_type': 0}]})
        self.assertEqual(group(report, '/list/0/lottery', 'viewer_fansclub')['paths'],
                         ['/list/0/viewer_is_fansclub'])
        self.assertEqual(group(report, '/list/1', 'viewer_fansclub')['state'], 'missing')
        report = inspect({'is_fansclub': 'true', 'list': [
            {'_viewer_is_fansclub': 1}, {'viewerIsFansclub': 'false'}]})
        self.assertFalse(group(report, '/list/0', 'viewer_fansclub')['conflict'])
        self.assertTrue(group(report, '/list/1', 'viewer_fansclub')['conflict'])
        for value in (True, False, 0, 1, 0.0, 1.0, '0', '1', 'true', 'false'):
            self.assertEqual(field(inspect({'is_fansclub': value}), '/is_fansclub')['state'],
                             'valid')
        for value in (' true ', 'TRUE', 2, None):
            self.assertEqual(field(inspect({'is_fansclub': value}), '/is_fansclub')['state'],
                             'invalid')

    def test_malicious_text_unknown_keys_and_credentials_never_leak(self):
        secret = 'private-name alice@example.invalid https://secret.invalid/x UID987654321'
        root = {'code': 0, 'message': secret, 'token': secret, secret: {'rp_type': 4},
                'data': {'id': 987654321, 'require_text': secret, 'requireText': secret,
                         'requireType': secret, 'intimacy_desc': secret,
                         'is_fansclub': secret, 'award_users': [{'uid': 987654321,
                         'name': secret}], 'list': [{'rp_type': 4, 'status': secret}]}}
        rendered = json.dumps(inspect(root), ensure_ascii=False)
        for forbidden in (secret, 'alice', 'example.invalid', 'secret.invalid', '987654321',
                          'award_users', 'message', 'token', 'canJoin', '资格通过'):
            self.assertNotIn(forbidden, rendered)

    def test_invalid_values_never_echo_and_numeric_bounds(self):
        for value in (None, 'private-string', ['private-string'],
                      {'private-key': 'private-string'}, True, -1, 9007199254740992, 1.5):
            report = inspect({'require_type': value})
            self.assertEqual(field(report, '/require_type')['state'], 'invalid')
            self.assertNotIn('value', field(report, '/require_type'))
            self.assertNotIn('private', json.dumps(report))
        for value in (0, 2147483648, 9007199254740991, 1.0, ' 01 '):
            self.assertEqual(field(inspect({'requireType': value}), '/requireType')['state'],
                             'valid')
        report = inspect({'require_text': 987654321, 'intimacy_desc': False})
        self.assertNotIn('value', field(report, '/require_text'))
        self.assertNotIn('value', field(report, '/intimacy_desc'))

    def test_duplicate_keys_including_escaped_rejected(self):
        for raw in (b'{"require_type":2,"require_type":3}',
                    b'{"private-key":1,"private-key":2}',
                    b'{"require_type":2,"require_\\u0074ype":3}'):
            report = inspector.inspect_bytes(raw)
            self.assertEqual(report['error'], 'duplicate_key')
            self.assertEqual(report['fields'], [])
            self.assertNotIn('private-key', json.dumps(report))

    def test_invalid_json_utf8_constants_and_large_numbers(self):
        cases = ((b'{"private-error":', 'invalid_json'), (b'\xffprivate-error', 'invalid_json'),
                 (b'{"x":NaN}', 'invalid_number'), (b'{"x":Infinity}', 'invalid_number'),
                 (b'{"x":1e9999}', 'invalid_number'),
                 (b'{"x":' + b'9' * 65 + b'}', 'numeric_limit'))
        for raw, error in cases:
            report = inspector.inspect_bytes(raw)
            self.assertEqual(report['error'], error)
            self.assertNotIn('private-error', json.dumps(report))

    def test_bom_and_original_hash(self):
        raw = b'\xef\xbb\xbf{"rp_type":4}'
        report = inspector.inspect_bytes(raw)
        self.assertTrue(report['ok'])
        self.assertEqual(report['sample_sha256'], hashlib.sha256(raw).hexdigest())

    def test_size_limit_boundary(self):
        raw = b'{}' + b' ' * (inspector.MAX_BYTES - 2)
        self.assertTrue(inspector.inspect_bytes(raw)['ok'])
        report = inspector.inspect_bytes(raw + b' ')
        self.assertEqual(report['error'], 'size_limit')
        self.assertIsNone(report['sample_sha256'])

    def test_depth_limit_before_parser_and_strings(self):
        def raw(depth):
            return ('{"x":' * depth + '0' + '}' * depth).encode()
        self.assertTrue(inspector.inspect_bytes(raw(inspector.MAX_DEPTH))['ok'])
        with mock.patch.object(inspector.json, 'loads', side_effect=AssertionError):
            self.assertEqual(inspector.inspect_bytes(raw(inspector.MAX_DEPTH + 1))['error'],
                             'depth_limit')
        self.assertTrue(inspect({'require_text': '[{\\"' * 200})['ok'])

    def test_node_limit_before_parser_and_boundary(self):
        self.assertTrue(inspector.inspect_bytes(b'{"x":1}', max_nodes=3)['ok'])
        self.assertEqual(inspector.inspect_bytes(b'{"x":1}', max_nodes=2)['error'], 'node_limit')
        raw = b'{"ignored":[' + b'0,' * (inspector.MAX_NODES - 3) + b'0]}'
        with mock.patch.object(inspector.json, 'loads', side_effect=AssertionError):
            self.assertEqual(inspector.inspect_bytes(raw)['error'], 'node_limit')

    def test_context_output_cap_and_no_partial_report(self):
        self.assertTrue(inspect({'list': [{}] * (inspector.MAX_CONTEXTS - 2)})['ok'])
        report = inspect({'list': [{}] * (inspector.MAX_CONTEXTS - 1)})
        self.assertEqual(report['error'], 'context_limit')
        self.assertEqual(report['fields'], [])
        self.assertEqual(report['structure'], [])

    def test_limits_cannot_be_raised_or_disabled(self):
        for limits in ({'max_bytes': inspector.MAX_BYTES + 1}, {'max_depth': 0},
                       {'max_nodes': -1}, {'max_depth': True}, {'max_nodes': 1.5}):
            self.assertEqual(inspector.inspect_bytes(b'{}', **limits)['error'], 'invalid_limits')

    def test_wrong_shapes_reject_without_partial_report(self):
        for root in (None, True, 7, 'private-error', {'list': None}, {'items': 'bad'},
                     {'lottery': 1}, {'list': [1]}, {'list': [{'rp_type': 4}, None]}):
            report = inspect(root)
            self.assertFalse(report['ok'])
            self.assertEqual(report['fields'], [])
            self.assertEqual(report['alias_groups'], [])
            self.assertNotIn('private-error', json.dumps(report))

    def test_input_unchanged_and_no_report_file(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'private-filename.json'
            raw = b'{"rp_type":4,"intimacy_desc":"private-text"}'
            source.write_bytes(raw)
            before = source.stat()
            names = sorted(os.listdir(folder))
            self.assertTrue(inspector.inspect_file(str(source))['ok'])
            self.assertEqual(source.read_bytes(), raw)
            self.assertEqual(before.st_mtime_ns, source.stat().st_mtime_ns)
            self.assertEqual(names, sorted(os.listdir(folder)))
            source.write_bytes(b' ' * (inspector.MAX_BYTES + 10))
            self.assertEqual(inspector.inspect_file(str(source))['error'], 'size_limit')

    def test_reject_remote_and_missing_paths_without_echo(self):
        for path in ('https://private-host.invalid/sample', '//private-host/sample',
                     '\\\\private-host\\sample', '\\\\?\\C:\\private-file', '', 'bad\x00path'):
            with mock.patch.object(inspector.os, 'open', side_effect=AssertionError):
                report = inspector.inspect_file(path)
                self.assertEqual(report['error'], 'not_local_regular_file')
                self.assertNotIn('private', json.dumps(report))
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(inspector.inspect_file(folder)['error'], 'not_local_regular_file')
            report = inspector.inspect_file(str(Path(folder) / 'private-missing.json'))
            self.assertEqual(report['error'], 'read_error')
            self.assertNotIn('private-missing', json.dumps(report))

    def test_reparse_point_rejected_without_open(self):
        details = type('Details', (), {'st_mode': 0o100644, 'st_file_attributes': 1024})()
        with mock.patch.object(inspector.os, 'lstat', return_value=details), \
                mock.patch.object(inspector.os, 'open', side_effect=AssertionError):
            self.assertEqual(inspector.inspect_file('local.json')['error'],
                             'not_local_regular_file')

    def test_cli_stdout_exit_codes_and_no_stderr_leaks(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'private-cli.json'
            for raw, code in ((b'{"require_type":2}', 0), (b'{"private-error":', 2)):
                source.write_bytes(raw)
                result = subprocess.run([sys.executable, '-B', str(SCRIPT), str(source)],
                                        capture_output=True, check=False)
                self.assertEqual(result.returncode, code)
                self.assertEqual(result.stderr, b'')
                self.assertEqual(json.loads(result.stdout)['ok'], code == 0)
                self.assertNotIn(b'private', result.stdout)

    def test_usage_never_echoes_arguments(self):
        for arguments in ([], ['private-one', 'private-two'], ['--private-option']):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = inspector.main(arguments)
            self.assertEqual(code, 2)
            self.assertEqual(json.loads(output.getvalue())['error'], 'usage_one_local_json_path')
            self.assertNotIn('private', output.getvalue())


if __name__ == '__main__':
    unittest.main()
