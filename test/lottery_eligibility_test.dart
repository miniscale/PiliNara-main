import 'package:PiliPlus/models_new/live/lottery_eligibility.dart';
import 'package:flutter_test/flutter_test.dart';

const _noFilters = LotteryEligibilityPreferences(
  ignoreMedal: false, ignoreGuard: false, ignoreLevel: false,
);
const _comparison = LotteryLevelComparisonMode.inclusiveMinimum(
  minimumThreshold: 1, maximumThreshold: 6,
);
final _sampledAt = DateTime.utc(2026, 12, 11, 10);

LotteryEligibilityBinding _binding({
  int accountId = 10, int accountRevision = 2, int canonicalRoomId = 30,
  int anchorUid = 40, int activityId = 50, String activityKind = 'anchor',
}) => LotteryEligibilityBinding(
  accountId: accountId, accountRevision: accountRevision,
  canonicalRoomId: canonicalRoomId, anchorUid: anchorUid,
  activityId: activityId, activityKind: activityKind,
);

LotteryLevelObservation _observation({
  LotteryEligibilityBinding? binding, DateTime? sampledAt,
  Object? isLogin = true, Object? mid = 10, Object? currentLevel = 6,
}) => LotteryLevelObservation(
  binding: binding ?? _binding(), sampledAt: sampledAt ?? _sampledAt,
  isLogin: isLogin, mid: mid, currentLevel: currentLevel,
);

LotteryEligibilityDiagnosis _level({
  Object? threshold = 4,
  LotteryEligibilityBinding? binding,
  LotteryLevelObservation? observation,
  LotteryLevelComparisonMode? comparison = _comparison,
  DateTime? now,
  Duration? maxAge = const Duration(minutes: 5),
  LotteryEligibilityPreferences preferences = _noFilters,
}) => LotteryEligibilityDiagnosis.diagnose(
  LotteryEligibilityCondition.parse({'require_type': 5, 'require_value': threshold}),
  binding: binding ?? _binding(), levelObservation: observation ?? _observation(),
  levelComparisonMode: comparison, now: now ?? _sampledAt,
  maxAge: maxAge, preferences: preferences,
);

void _expectUnknown(LotteryEligibilityDiagnosis diagnosis, {String? reason}) {
  expect(diagnosis.status, LotteryEligibilityStatus.unknown);
  expect(diagnosis.levelComparison, LotteryLevelComparison.unknown);
  if (reason != null) expect(diagnosis.reason, reason);
}

void main() {
  group('structured aliases', () {
    for (final typeKey in ['require_type', 'requireType']) {
      for (final valueKey in ['require_value', 'requireValue']) {
        for (final code in [0, 1, 2, 3, 4, 5, 99]) {
          test('$typeKey/$valueKey code=$code', () {
            final condition = LotteryEligibilityCondition.parse({
              typeKey: code, valueKey: '0',
            });
            expect(condition.requireType.state, LotteryEligibilityFieldState.valid);
            expect(condition.requireType.value, code);
            expect(condition.requireValue.state, LotteryEligibilityFieldState.valid);
            expect(condition.requireValue.value, 0);
            expect(condition.kind, {
              0: LotteryEligibilityKind.none, 1: LotteryEligibilityKind.follow,
              2: LotteryEligibilityKind.medal, 3: LotteryEligibilityKind.guard,
              5: LotteryEligibilityKind.level,
            }[code] ?? LotteryEligibilityKind.unknown);
          });
        }
      }
    }

    for (final keys in [
      ['require_type', 'requireType'], ['require_value', 'requireValue'],
    ]) {
      LotteryEligibilityIntegerField field(Map data) {
        final condition = LotteryEligibilityCondition.parse(data);
        return keys.first == 'require_type' ? condition.requireType : condition.requireValue;
      }

      test('${keys.first} missing differs from explicit zero', () {
        final missing = field({});
        expect(missing.isPresent, false);
        expect(missing.state, LotteryEligibilityFieldState.missing);
        expect(missing.value, null);
        final zero = field({keys.first: 0});
        expect(zero.isPresent, true);
        expect(zero.state, LotteryEligibilityFieldState.valid);
        expect(zero.value, 0);
      });
      test('${keys.first} equal aliases retain both spellings', () {
        final parsed = field({keys.first: 5, keys.last: '5'});
        expect(parsed.value, 5);
        expect(parsed.aliases.length, 2);
        expect(parsed.hasConflict, false);
        expect(parsed.invalidAliases, isEmpty);
      });
      test('${keys.first} different valid aliases conflict', () {
        final parsed = field({keys.first: 0, keys.last: 5});
        expect(parsed.state, LotteryEligibilityFieldState.conflict);
        expect(parsed.hasConflict, true);
        expect(parsed.value, null);
      });
      for (final badKey in keys) {
        test('${keys.first} invalid $badKey poisons valid sibling', () {
          final parsed = field({
            keys.first: 5, keys.last: 5, badKey: null,
          });
          expect(parsed.state, LotteryEligibilityFieldState.invalid);
          expect(parsed.value, null);
          expect(parsed.invalidAliases, [badKey]);
        });
      }
      final invalids = <Object?>[
        null, true, false, -1, -0.5, 1.2, double.nan, double.infinity,
        double.negativeInfinity, 9007199254740992, 9007199254740992.0,
        '9007199254740992', '9999999999999999999999999999999999999',
        '', ' ', '-1', '+1', '1.0', '1e2', '0x10', '1 2', '１２', [], {},
      ];
      for (var i = 0; i < invalids.length; i++) {
        test('${keys.first} rejects invalid input #$i', () {
          final parsed = field({keys.first: invalids[i]});
          expect(parsed.isPresent, true);
          expect(parsed.state, LotteryEligibilityFieldState.invalid);
          expect(parsed.value, null);
        });
      }
      final valid = <Object>[0, 6, 0.0, 6.0, '0', '06', ' 6 ',
        9007199254740991, 9007199254740991.0, '9007199254740991'];
      for (var i = 0; i < valid.length; i++) {
        test('${keys.first} accepts safe integral input #$i', () {
          final parsed = field({keys.first: valid[i]});
          expect(parsed.state, LotteryEligibilityFieldState.valid);
          expect(parsed.value == 0 || parsed.value == 6 ||
            parsed.value == lotteryEligibilityMaxSafeInteger, true);
        });
      }
    }
    test('field alias snapshots are immutable', () {
      final input = <String, Object?>{'require_type': 5};
      final field = LotteryEligibilityCondition.parse(input).requireType;
      input['require_type'] = 0;
      expect(field.value, 5);
      expect(() => field.aliases['require_type'] = 0, throwsUnsupportedError);
    });
  });

  group('filter preference is independent from eligibility', () {
    for (final code in [2, 3, 5]) {
      for (final threshold in [0, 1, 3]) {
        test('identity type=$code threshold=$threshold stays unknown unfiltered', () {
          final condition = LotteryEligibilityCondition.parse({
            'require_type': code, 'require_value': threshold,
          });
          final hidden = LotteryEligibilityDiagnosis.diagnose(condition);
          final visible = LotteryEligibilityDiagnosis.diagnose(condition,
            preferences: _noFilters);
          expect(hidden.filteredOut, true);
          expect(visible.filteredOut, false);
          _expectUnknown(hidden);
          _expectUnknown(visible);
          expect(hidden.reason, visible.reason);
        });
      }
    }
    for (final code in [0, 1, 4, 6, 9007199254740991]) {
      test('nonidentity or unsupported type=$code not treated as identity filter', () {
        final condition = LotteryEligibilityCondition.parse({'require_type': code});
        final diagnosis = LotteryEligibilityDiagnosis.diagnose(condition);
        expect(diagnosis.filteredOut, false);
        if (code == 0) {
          expect(diagnosis.status, LotteryEligibilityStatus.satisfied);
          expect(diagnosis.reason, 'noIdentityCondition');
        } else {
          _expectUnknown(diagnosis);
        }
      });
    }
    for (final input in <Map>[
      {}, {'require_type': null}, {'require_type': 2, 'requireType': 3},
      {'require_type': 0, 'require_value': null},
      {'require_type': 0, 'require_value': 1},
      {'require_type': 0, 'require_value': 0, 'requireValue': 1},
      {'require_type': 5},
    ]) {
      test('ambiguous condition $input remains unknown', () {
        _expectUnknown(LotteryEligibilityDiagnosis.diagnose(
          LotteryEligibilityCondition.parse(input), preferences: _noFilters,
        ));
      });
    }
    test('none with explicit zero only satisfies absence of identity condition', () {
      final diagnosis = LotteryEligibilityDiagnosis.diagnose(
        LotteryEligibilityCondition.parse({'require_type': 0, 'require_value': 0}));
      expect(diagnosis.status, LotteryEligibilityStatus.satisfied);
      expect(diagnosis.levelComparison, LotteryLevelComparison.unknown);
    });
    for (final code in [2, 3]) {
      test('type=$code ignores even fresh level observations and guessed metadata', () {
        final diagnosis = LotteryEligibilityDiagnosis.diagnose(
          LotteryEligibilityCondition.parse({
            'require_type': code, 'require_value': 1,
            'hasMedal': true, 'curr_weared_v2': true, 'guard_level': 3,
          }),
          binding: _binding(), levelObservation: _observation(),
          levelComparisonMode: _comparison, now: _sampledAt,
          maxAge: const Duration(minutes: 5), preferences: _noFilters,
        );
        _expectUnknown(diagnosis);
      });
    }
    test('filter switches are specific to each identity kind', () {
      const preferences = LotteryEligibilityPreferences(ignoreMedal: false);
      expect(preferences.filters(LotteryEligibilityKind.medal), false);
      expect(preferences.filters(LotteryEligibilityKind.guard), true);
      expect(preferences.filters(LotteryEligibilityKind.level), true);
    });
  });

  group('level arithmetic never grants eligibility', () {
    for (final level in [0, 3, 4, 6]) {
      test('level=$level compares separately; status remains unknown', () {
        final diagnosis = _level(observation: _observation(currentLevel: level));
        expect(diagnosis.status, LotteryEligibilityStatus.unknown);
        expect(diagnosis.levelComparison, level >= 4
            ? LotteryLevelComparison.atOrAbove : LotteryLevelComparison.below);
        expect(diagnosis.reason, 'level.offlineComparisonOnly');
        expect(diagnosis.filteredOut, false);
      });
    }
    test('default filtering hides a high observed level without changing status', () {
      final diagnosis = _level(preferences: const LotteryEligibilityPreferences());
      expect(diagnosis.filteredOut, true);
      expect(diagnosis.status, LotteryEligibilityStatus.unknown);
      expect(diagnosis.levelComparison, LotteryLevelComparison.atOrAbove);
    });
    test('no default threshold semantics even with high level', () {
      _expectUnknown(_level(comparison: null), reason: 'level.thresholdSemanticsUnknown');
    });
    test('zero threshold is not silently interpreted as unrestricted', () {
      _expectUnknown(_level(threshold: 0), reason: 'level.thresholdSemanticsUnknown');
      final explicit = _level(threshold: 0,
        comparison: const LotteryLevelComparisonMode.inclusiveMinimum(
          minimumThreshold: 0, maximumThreshold: 6));
      expect(explicit.levelComparison, LotteryLevelComparison.atOrAbove);
      expect(explicit.status, LotteryEligibilityStatus.unknown);
    });
    for (final range in [
      const LotteryLevelComparisonMode.inclusiveMinimum(minimumThreshold: -1, maximumThreshold: 6),
      const LotteryLevelComparisonMode.inclusiveMinimum(minimumThreshold: 5, maximumThreshold: 4),
      const LotteryLevelComparisonMode.inclusiveMinimum(minimumThreshold: 0, maximumThreshold: 9007199254740992),
      const LotteryLevelComparisonMode.inclusiveMinimum(minimumThreshold: 0, maximumThreshold: 3),
    ]) {
      test('invalid or unsupported comparison range ${range.minimumThreshold}/${range.maximumThreshold}', () {
        _expectUnknown(_level(comparison: range), reason: 'level.thresholdSemanticsUnknown');
      });
    }
    test('missing level observation, binding, clock or maxAge has no fallback', () {
      final condition = LotteryEligibilityCondition.parse({'require_type': 5, 'require_value': 4});
      for (var omitted = 0; omitted < 4; omitted++) {
        _expectUnknown(LotteryEligibilityDiagnosis.diagnose(condition,
          binding: omitted == 0 ? null : _binding(),
          levelObservation: omitted == 1 ? null : _observation(),
          levelComparisonMode: _comparison,
          now: omitted == 2 ? null : _sampledAt,
          maxAge: omitted == 3 ? null : const Duration(minutes: 5),
        ));
      }
    });
    for (final badBinding in [
      _binding(accountId: 11), _binding(accountRevision: 3),
      _binding(canonicalRoomId: 31), _binding(anchorUid: 41),
      _binding(activityId: 51), _binding(activityKind: 'redPocket'),
      _binding(accountId: 0), _binding(accountRevision: -1),
      _binding(canonicalRoomId: 0), _binding(anchorUid: 0),
      _binding(activityId: 0), _binding(activityKind: ' '),
      _binding(accountId: 9007199254740992),
    ]) {
      test('mismatched or invalid captured scope ${badBinding.accountId}/${badBinding.accountRevision}/${badBinding.canonicalRoomId}/${badBinding.anchorUid}/${badBinding.activityId}/${badBinding.activityKind}', () {
        _expectUnknown(_level(observation: _observation(binding: badBinding)),
          reason: 'level.bindingMismatch');
        _expectUnknown(_level(binding: badBinding), reason: 'level.bindingMismatch');
      });
    }
    test('identically invalid bindings do not match', () {
      final invalid = _binding(accountId: 0);
      _expectUnknown(_level(binding: invalid,
        observation: _observation(binding: invalid)), reason: 'level.bindingMismatch');
    });
    final invalidProfiles = <LotteryLevelObservation>[
      _observation(isLogin: null), _observation(isLogin: false),
      _observation(isLogin: 1), _observation(isLogin: 'true'),
      _observation(mid: null), _observation(mid: 11), _observation(mid: true),
      _observation(mid: 10.1), _observation(mid: '1e1'),
      _observation(currentLevel: null), _observation(currentLevel: -1),
      _observation(currentLevel: 6.1), _observation(currentLevel: true),
      _observation(currentLevel: double.nan),
      _observation(currentLevel: 9007199254740992),
    ];
    for (var i = 0; i < invalidProfiles.length; i++) {
      test('invalid raw profile #$i cannot compare or grant eligibility', () {
        _expectUnknown(_level(observation: invalidProfiles[i]),
          reason: 'level.invalidObservation');
      });
    }
    test('safe numeric profile strings compare without authorizing', () {
      final diagnosis = _level(observation: _observation(mid: '10', currentLevel: '6'));
      expect(diagnosis.levelComparison, LotteryLevelComparison.atOrAbove);
      expect(diagnosis.status, LotteryEligibilityStatus.unknown);
    });
    for (final maxAge in [null, Duration.zero, const Duration(seconds: -1)]) {
      test('missing/nonpositive freshness policy $maxAge remains unknown', () {
        _expectUnknown(_level(maxAge: maxAge), reason: 'level.freshnessPolicyMissingOrInvalid');
      });
    }
    test('exact expiry boundary included, later sample rejected', () {
      final boundary = _level(now: _sampledAt.add(const Duration(minutes: 5)));
      expect(boundary.levelComparison, LotteryLevelComparison.atOrAbove);
      expect(boundary.status, LotteryEligibilityStatus.unknown);
      _expectUnknown(_level(now: _sampledAt.add(const Duration(minutes: 5, microseconds: 1))),
        reason: 'level.staleOrClockRollback');
    });
    test('future sample / clock rollback remains unknown', () {
      _expectUnknown(_level(now: _sampledAt.subtract(const Duration(microseconds: 1))),
        reason: 'level.staleOrClockRollback');
      _expectUnknown(_level(observation: _observation(
        sampledAt: _sampledAt.add(const Duration(days: 1)))),
        reason: 'level.staleOrClockRollback');
    });
    test('offset representations compare by instant', () {
      final diagnosis = _level(now: DateTime.parse('2026-12-11T18:00:00+08:00'));
      expect(diagnosis.levelComparison, LotteryLevelComparison.atOrAbove);
      expect(diagnosis.status, LotteryEligibilityStatus.unknown);
    });
    test('invalid and conflicting thresholds suppress even fresh arithmetic', () {
      for (final value in [null, -1, '4.0', true, 9007199254740992]) {
        _expectUnknown(_level(threshold: value));
      }
      final condition = LotteryEligibilityCondition.parse({
        'require_type': 5, 'require_value': 4, 'requireValue': 5,
      });
      _expectUnknown(LotteryEligibilityDiagnosis.diagnose(condition,
        binding: _binding(), levelObservation: _observation(),
        levelComparisonMode: _comparison, now: _sampledAt,
        maxAge: const Duration(minutes: 5)), reason: 'requireValue.conflict');
    });
  });
}
