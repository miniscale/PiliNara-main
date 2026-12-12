"""Bounded offline inspection of explicitly supplied historical JSON samples.

Only Python's standard library is used. Sample text and identifiers are never
reproduced. This module has no application imports or networking operations.
"""
import hashlib
import json
import math
import os
import stat
import sys

MAX_BYTES = 1024 * 1024
MAX_DEPTH = 32
MAX_NODES = 20000
MAX_CONTEXTS = 256
MAX_NUMBER = 9007199254740991
TEXT_FIELDS = ('require_text', 'requireText', 'intimacy_desc')
VIEWER_FIELDS = ('is_fansclub', '_viewer_is_fansclub', 'viewer_is_fansclub',
                 'viewerIsFansclub')
ID_FIELDS = ('id', 'lot_id', 'lottery_id', 'lotteryId')
BOOL_FIELDS = VIEWER_FIELDS + ('is_guard', 'need_follow')
NUMBER_FIELDS = (
    'require_type', 'requireType', 'require_value', 'requireValue', 'rp_type',
    'lot_status', 'user_status', 'status', 'join_type', 'join_requirement',
    'receive_type', 'total_price', 'gift_id', 'gift_num', 'gift_price',
    'cur_gift_num',
)
FIELDS = NUMBER_FIELDS + TEXT_FIELDS + BOOL_FIELDS + ID_FIELDS
ALIASES = (('requirement_type', ('require_type', 'requireType')),
           ('requirement_value', ('require_value', 'requireValue')),
           ('identifier', ID_FIELDS),
           ('requirement_text', ('require_text', 'requireText')))
OBJECT_CONTAINERS = ('data', 'anchor', 'lottery', 'lottery_info', 'info', 'lot_info')
ARRAY_CONTAINERS = ('list', 'items')


class SampleError(ValueError):
    """A static public error identifier; never include sample text."""


def _base():
    return {'notice': '历史样本，只读，资格未知', 'sample_sha256': None,
            'ok': False, 'format': 'unknown', 'structure': [],
            'fields': [], 'alias_groups': []}


def _preflight(text, max_depth, max_nodes):
    # Containers, string tokens (including keys), and scalar tokens each count
    # as one node. Overcounting JSON value nodes bounds allocation before loads.
    depth = nodes = 0
    in_string = escaped = in_scalar = False
    for char in text:
        if in_string:
            if escaped:
                escaped = False
            elif char == '\\':
                escaped = True
            elif char == '"':
                in_string = False
            continue
        if char == '"':
            nodes += 1
            in_string = True
            in_scalar = False
        elif char in '[{':
            depth += 1
            nodes += 1
            in_scalar = False
            if depth > max_depth:
                raise SampleError('depth_limit')
        elif char in ']}':
            depth -= 1
            in_scalar = False
        elif char in ',: \t\r\n':
            in_scalar = False
        elif not in_scalar:
            nodes += 1
            in_scalar = True
        if nodes > max_nodes:
            raise SampleError('node_limit')


def _pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise SampleError('duplicate_key')
        result[key] = value
    return result


def _integer(text):
    if len(text) > 64:
        raise SampleError('numeric_limit')
    return int(text)


def _float(text):
    value = float(text)
    if not math.isfinite(value):
        raise SampleError('invalid_number')
    return value


def _constant(_text):
    raise SampleError('invalid_number')


def _kind(value):
    if value is None:
        return 'null'
    return {bool: 'boolean', int: 'integer', float: 'number', str: 'string',
            list: 'array', dict: 'object'}[type(value)]


def _normalized(key, value):
    """Mirror local parser scalar rules, without publishing normalized strings."""
    if key in TEXT_FIELDS:
        return value if type(value) is str else None
    if key in BOOL_FIELDS:
        if type(value) is bool:
            return value
        if type(value) in (int, float) and value in (0, 1):
            return bool(value)
        if type(value) is str:
            return {'0': False, 'false': False, '1': True, 'true': True}.get(value)
        return None
    identifier = key in ID_FIELDS
    if type(value) is str:
        text = value if identifier else value.strip()
        if not text or any(char not in '0123456789' for char in text):
            return None
        # Leading zeros do not enlarge numeric magnitude or conversion work.
        digits = text.lstrip('0') or '0'
        if len(digits) > 16:
            return None
        number = int(digits)
    elif type(value) is int:
        number = value
    elif not identifier and type(value) is float and value.is_integer():
        number = int(value)
    else:
        return None
    return number if (1 if identifier else 0) <= number <= MAX_NUMBER else None


def _valid(key, value):
    return _normalized(key, value) is not None


def _field(obj, path, key):
    record = {'path': path + '/' + key, 'present': key in obj, 'state': 'missing'}
    if key not in obj:
        return record
    value = obj[key]
    record['type'] = _kind(value)
    record['state'] = 'valid' if _valid(key, value) else 'invalid'
    if isinstance(value, (str, list, dict)):
        record['length'] = len(value)
    # Identifiers and free text never expose even numeric/boolean substitutions.
    if (record['state'] == 'valid' and key in NUMBER_FIELDS + BOOL_FIELDS
            and key != 'gift_id' and type(value) in (int, float, bool)):
        record['value'] = value
    return record


def _same(left, right):
    """JSON equality without coercing nested booleans to numeric values."""
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return left.keys() == right.keys() and all(
            _same(value, right[key]) for key, value in left.items())
    if isinstance(left, list):
        return len(left) == len(right) and all(
            _same(a, b) for a, b in zip(left, right))
    return left == right


def _alias_group(name, members, scope):
    paths = [path for path, _key, _value in members]
    raw_conflict = len(members) > 1 and any(
        not _same(members[0][2], value) for _path, _key, value in members[1:])
    normalized = [_normalized(key, value) for _path, key, value in members]
    valid_values = [value for value in normalized if value is not None]
    conflict = len(set(valid_values)) > 1
    invalid = any(value is None for value in normalized)
    state = ('missing' if not members else 'invalid' if invalid else
             'conflict' if conflict else 'valid')
    return {'group': name, 'scope_path': scope, 'paths': paths,
            'state': state, 'conflict': conflict, 'invalid': invalid,
            'raw_conflict': raw_conflict}


def _context(report, obj, path, inherited_viewer):
    report['fields'].extend(_field(obj, path, key) for key in FIELDS)
    for name, keys in ALIASES:
        members = [(path + '/' + key, key, obj[key]) for key in keys if key in obj]
        report['alias_groups'].append(_alias_group(name, members, path))
    # A new tuple per branch ensures a sibling cannot become an ancestor.
    viewer = inherited_viewer + tuple((path + '/' + key, key, obj[key])
                                     for key in VIEWER_FIELDS if key in obj)
    report['alias_groups'].append(_alias_group('viewer_fansclub', viewer, path))
    return viewer


def _walk(report, node, path='', inherited_viewer=()):
    if len(report['structure']) >= MAX_CONTEXTS:
        raise SampleError('context_limit')
    report['structure'].append({'path': path, 'type': _kind(node),
                                'length': len(node)})
    if isinstance(node, dict):
        viewer = _context(report, node, path, inherited_viewer)
        for key in OBJECT_CONTAINERS + ARRAY_CONTAINERS:
            if key not in node:
                continue
            child = node[key]
            # Production payload selection accepts maps/lists at every known key.
            if not isinstance(child, (dict, list)):
                raise SampleError('invalid_container')
            _walk(report, child, path + '/' + key, viewer)
    else:
        for index, item in enumerate(node):
            if not isinstance(item, dict):
                raise SampleError('invalid_list_item')
            _walk(report, item, path + '/' + str(index), inherited_viewer)


def inspect_bytes(raw, *, max_bytes=MAX_BYTES, max_depth=MAX_DEPTH,
                  max_nodes=MAX_NODES):
    """Inspect bytes; embedded callers may lower, never raise, hard limits."""
    report = _base()
    if (type(max_bytes) is not int or not 0 < max_bytes <= MAX_BYTES or
            type(max_depth) is not int or not 0 < max_depth <= MAX_DEPTH or
            type(max_nodes) is not int or not 0 < max_nodes <= MAX_NODES):
        report['error'] = 'invalid_limits'
        return report
    if len(raw) > max_bytes:
        report['error'] = 'size_limit'
        return report
    report['sample_sha256'] = hashlib.sha256(raw).hexdigest()
    try:
        text = raw.decode('utf-8-sig')
        _preflight(text, max_depth, max_nodes)
        root = json.loads(text, object_pairs_hook=_pairs, parse_int=_integer,
                          parse_float=_float, parse_constant=_constant)
        path, data = '', root
        if isinstance(root, dict) and ('code' in root or 'data' in root):
            report['format'] = 'envelope'
            if ('code' not in root or 'data' not in root or
                    type(root['code']) not in (int, float) or root['code'] != 0 or
                    not isinstance(root['data'], (dict, list))):
                raise SampleError('invalid_envelope')
            data, path = root['data'], '/data'
        else:
            report['format'] = 'bare_data'
        if not isinstance(data, (dict, list)):
            raise SampleError('invalid_data')
        report['shape'] = 'array' if isinstance(data, list) else 'object'
        # Envelope-level viewer fields, if present, are preserved as ancestors.
        if path:
            _walk(report, root)
        else:
            _walk(report, data)
        report['ok'] = True
    except SampleError as error:
        report['error'] = str(error)
    except (UnicodeError, ValueError, RecursionError, OverflowError):
        report['error'] = 'invalid_json'
    if not report['ok']:
        # Never leave a partial success-looking field/alias report on rejection.
        report['structure'] = []
        report['fields'] = []
        report['alias_groups'] = []
    return report


def _local_regular(path):
    if not isinstance(path, str) or not path or '\x00' in path:
        return False
    portable = path.replace('\\', '/')
    if portable.startswith('//') or '://' in portable:
        return False
    # Reject symlinks/reparse points in every existing component, not only leaf.
    current = os.path.abspath(path)
    while True:
        details = os.lstat(current)
        if stat.S_ISLNK(details.st_mode) or getattr(details, 'st_file_attributes', 0) & 1024:
            return False
        parent = os.path.dirname(current)
        if parent == current:
            break
        current = parent
    return stat.S_ISREG(os.lstat(path).st_mode)


def inspect_file(path):
    """Read one explicit regular local file, at most MAX_BYTES + 1 bytes."""
    report = _base()
    try:
        if not _local_regular(path):
            report['error'] = 'not_local_regular_file'
            return report
        flags = os.O_RDONLY | getattr(os, 'O_BINARY', 0)
        flags |= getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0)
        descriptor = os.open(path, flags)
        with os.fdopen(descriptor, 'rb') as source:
            if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                report['error'] = 'not_local_regular_file'
                return report
            raw = source.read(MAX_BYTES + 1)
        return inspect_bytes(raw)
    except (OSError, ValueError):
        report['error'] = 'read_error'
        return report


def main(argv=None):
    # Avoid argparse: it echoes bad arguments and local paths.
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 1 or args[0].startswith('-'):
        report = _base()
        report['error'] = 'usage_one_local_json_path'
    else:
        report = inspect_file(args[0])
    print(json.dumps(report, ensure_ascii=True, allow_nan=False, indent=2))
    return 0 if report['ok'] else 2


if __name__ == '__main__':
    sys.exit(main())
