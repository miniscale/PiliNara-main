/// Pure offline diagnostics. None of these results authorize participation.
/// In particular, this model does not alter LiveLottery.joinSafety.
const lotteryEligibilityMaxSafeInteger = 9007199254740991;

enum LotteryEligibilityFieldState { missing, valid, invalid, conflict }
enum LotteryEligibilityKind { none, follow, medal, guard, level, unknown }
enum LotteryEligibilityStatus { satisfied, unsatisfied, unknown }

/// Arithmetic only; atOrAbove is never evidence of participation eligibility.
enum LotteryLevelComparison { below, atOrAbove, unknown }

int? _integer(Object? raw) {
  if (raw is int) {
    return raw >= 0 && raw <= lotteryEligibilityMaxSafeInteger ? raw : null;
  }
  if (raw is double) {
    return raw.isFinite && raw >= 0 &&
            raw <= lotteryEligibilityMaxSafeInteger &&
            raw == raw.truncateToDouble()
        ? raw.toInt() : null;
  }
  if (raw is String && RegExp(r'^[0-9]+$').hasMatch(raw.trim())) {
    final parsed = int.tryParse(raw.trim());
    return parsed != null && parsed <= lotteryEligibilityMaxSafeInteger
        ? parsed : null;
  }
  return null;
}

/// Retains presence, invalid aliases and disagreement independently. Invalid
/// input never falls back to a valid sibling alias or to zero.
class LotteryEligibilityIntegerField {
  LotteryEligibilityIntegerField._(Map<String, Object?> aliases)
      : aliases = Map.unmodifiable(aliases),
        invalidAliases = List.unmodifiable(aliases.entries
            .where((entry) => _integer(entry.value) == null)
            .map((entry) => entry.key)),
        hasConflict = aliases.values.map(_integer).whereType<int>().toSet().length > 1;

  factory LotteryEligibilityIntegerField.parse(
      Map data, String snakeCase, String camelCase) {
    return LotteryEligibilityIntegerField._({
      for (final key in [snakeCase, camelCase])
        if (data.containsKey(key)) key: data[key],
    });
  }

  final Map<String, Object?> aliases;
  final List<String> invalidAliases;
  final bool hasConflict;
  bool get isPresent => aliases.isNotEmpty;
  LotteryEligibilityFieldState get state {
    if (!isPresent) return LotteryEligibilityFieldState.missing;
    if (invalidAliases.isNotEmpty) return LotteryEligibilityFieldState.invalid;
    if (hasConflict) return LotteryEligibilityFieldState.conflict;
    return LotteryEligibilityFieldState.valid;
  }
  int? get value => state == LotteryEligibilityFieldState.valid
      ? _integer(aliases.values.first) : null;
}

class LotteryEligibilityCondition {
  const LotteryEligibilityCondition._(this.requireType, this.requireValue);
  factory LotteryEligibilityCondition.parse(Map data) =>
      LotteryEligibilityCondition._(
        LotteryEligibilityIntegerField.parse(data, 'require_type', 'requireType'),
        LotteryEligibilityIntegerField.parse(data, 'require_value', 'requireValue'),
      );
  final LotteryEligibilityIntegerField requireType;
  final LotteryEligibilityIntegerField requireValue;
  LotteryEligibilityKind get kind => switch (requireType.value) {
    0 => LotteryEligibilityKind.none,
    1 => LotteryEligibilityKind.follow,
    2 => LotteryEligibilityKind.medal,
    3 => LotteryEligibilityKind.guard,
    5 => LotteryEligibilityKind.level,
    _ => LotteryEligibilityKind.unknown,
  };
}

/// Discovery/display preferences only; switching a filter off grants nothing.
class LotteryEligibilityPreferences {
  const LotteryEligibilityPreferences({
    this.ignoreMedal = true, this.ignoreGuard = true, this.ignoreLevel = true,
  });
  final bool ignoreMedal;
  final bool ignoreGuard;
  final bool ignoreLevel;
  bool filters(LotteryEligibilityKind kind) => switch (kind) {
    LotteryEligibilityKind.medal => ignoreMedal,
    LotteryEligibilityKind.guard => ignoreGuard,
    LotteryEligibilityKind.level => ignoreLevel,
    _ => false,
  };
}

/// Captured scope, including the canonical (real, not short) room ID. Callers
/// must obtain these identities explicitly; the offline model cannot resolve IDs.
class LotteryEligibilityBinding {
  const LotteryEligibilityBinding({
    required this.accountId, required this.accountRevision,
    required this.canonicalRoomId, required this.anchorUid,
    required this.activityId, required this.activityKind,
  });
  final int accountId;
  final int accountRevision;
  final int canonicalRoomId;
  final int anchorUid;
  final int activityId;
  final String activityKind;
  bool get isValid =>
      [accountId, canonicalRoomId, anchorUid, activityId]
          .every((id) => id > 0 && _integer(id) != null) &&
      _integer(accountRevision) != null && activityKind.trim().isNotEmpty;
  bool matches(LotteryEligibilityBinding other) => isValid && other.isValid &&
      accountId == other.accountId && accountRevision == other.accountRevision &&
      canonicalRoomId == other.canonicalRoomId && anchorUid == other.anchorUid &&
      activityId == other.activityId && activityKind == other.activityKind;
}

/// Explicit, offline-only level observation. Raw fields are checked strictly:
/// login must be boolean true, mid must equal the captured account, and level
/// must be a safe nonnegative integer. No network or cache adapter is provided.
class LotteryLevelObservation {
  const LotteryLevelObservation({
    required this.binding, required this.sampledAt, required this.isLogin,
    required this.mid, required this.currentLevel,
  });
  final LotteryEligibilityBinding binding;
  final DateTime sampledAt;
  final Object? isLogin;
  final Object? mid;
  final Object? currentLevel;
}

/// Caller-selected comparison mode for offline analysis, NOT a verified server
/// contract. docs/lottery_eligibility_review.md (2026-12-11), lines 36-41 and
/// 53-60, explicitly leaves threshold direction, zero and range unconfirmed.
/// Callers must establish reliable semantics outside this model before selecting
/// a mode and its supported range. Omit it when semantics are unknown. There is
/// no default range or freshness policy, and no participation authorization API.
class LotteryLevelComparisonMode {
  const LotteryLevelComparisonMode.inclusiveMinimum({
    required this.minimumThreshold, required this.maximumThreshold,
  });
  final int minimumThreshold;
  final int maximumThreshold;
  bool supports(int threshold) => _integer(minimumThreshold) != null &&
      _integer(maximumThreshold) != null && minimumThreshold <= maximumThreshold &&
      threshold >= minimumThreshold && threshold <= maximumThreshold;
}

class LotteryEligibilityDiagnosis {
  const LotteryEligibilityDiagnosis._({
    required this.condition, required this.status, required this.reason,
    required this.filteredOut,
    this.levelComparison = LotteryLevelComparison.unknown,
  });
  final LotteryEligibilityCondition condition;

  /// Identity condition only. A type-0 satisfied result means no identity
  /// condition, not that all lottery requirements are satisfied. There is no
  /// canJoin/authorization API. The current protocol evidence cannot establish
  /// satisfied or unsatisfied for types 1/2/3/5, including explicit logged-out
  /// profile snapshots whose acquisition contract is not established here.
  final LotteryEligibilityStatus status;
  final String reason;
  final bool filteredOut;
  final LotteryLevelComparison levelComparison;

  /// Diagnoses this identity condition only, never all participation conditions.
  /// Missing threshold is tolerated only for none/follow; an explicitly invalid
  /// threshold always stays unknown. Medal and guard have no verified contract.
  /// Optional level arithmetic is separate from eligibility and cannot change
  /// status. Its comparison mode, supported range, time and maxAge are explicit.
  static LotteryEligibilityDiagnosis diagnose(
    LotteryEligibilityCondition condition, {
    LotteryEligibilityPreferences preferences = const LotteryEligibilityPreferences(),
    LotteryEligibilityBinding? binding,
    LotteryLevelObservation? levelObservation,
    LotteryLevelComparisonMode? levelComparisonMode,
    DateTime? now,
    Duration? maxAge,
  }) {
    LotteryEligibilityDiagnosis result(LotteryEligibilityStatus status, String reason,
        {LotteryLevelComparison comparison = LotteryLevelComparison.unknown}) =>
        LotteryEligibilityDiagnosis._(condition: condition, status: status,
          reason: reason, filteredOut: preferences.filters(condition.kind),
          levelComparison: comparison);
    LotteryEligibilityDiagnosis unknown(String reason) =>
        result(LotteryEligibilityStatus.unknown, reason);
    if (condition.requireType.state != LotteryEligibilityFieldState.valid) {
      return unknown('requireType.${condition.requireType.state.name}');
    }
    if (condition.requireValue.isPresent &&
        condition.requireValue.state != LotteryEligibilityFieldState.valid) {
      return unknown('requireValue.${condition.requireValue.state.name}');
    }
    switch (condition.kind) {
      case LotteryEligibilityKind.none:
        if (condition.requireValue.value != null && condition.requireValue.value != 0) {
          return unknown('none.nonzeroThreshold');
        }
        return result(LotteryEligibilityStatus.satisfied, 'noIdentityCondition');
      case LotteryEligibilityKind.follow:
        return unknown('follow.noObservation');
      case LotteryEligibilityKind.medal:
        return unknown('medal.noVerifiedContract');
      case LotteryEligibilityKind.guard:
        return unknown('guard.noVerifiedContract');
      case LotteryEligibilityKind.unknown:
        return unknown('unsupportedType');
      case LotteryEligibilityKind.level:
        final threshold = condition.requireValue.value;
        if (threshold == null) return unknown('requireValue.missing');
        if (levelComparisonMode == null || !levelComparisonMode.supports(threshold)) {
          return unknown('level.thresholdSemanticsUnknown');
        }
        if (binding == null || levelObservation == null) {
          return unknown('level.observationMissing');
        }
        if (!binding.matches(levelObservation.binding)) {
          return unknown('level.bindingMismatch');
        }
        if (levelObservation.isLogin != true ||
            levelObservation.isLogin is! bool ||
            _integer(levelObservation.mid) != binding.accountId ||
            _integer(levelObservation.currentLevel) == null) {
          return unknown('level.invalidObservation');
        }
        if (now == null || maxAge == null || maxAge <= Duration.zero) {
          return unknown('level.freshnessPolicyMissingOrInvalid');
        }
        final age = now.difference(levelObservation.sampledAt);
        if (age < Duration.zero || age > maxAge) {
          return unknown('level.staleOrClockRollback');
        }
        return result(LotteryEligibilityStatus.unknown,
            'level.offlineComparisonOnly',
            comparison: _integer(levelObservation.currentLevel)! >= threshold
                ? LotteryLevelComparison.atOrAbove
                : LotteryLevelComparison.below);
    }
  }
}
