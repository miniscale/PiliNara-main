import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:flutter_test/flutter_test.dart';

final _start = DateTime.utc(2026, 12, 12, 8);
final _end = _start.add(const Duration(minutes: 1));
final _cleanupAt = _end.add(const Duration(seconds: 5));

LotteryActionEntry _entry({int target = 42, DateTime? createdAt, DateTime? endsAt}) =>
    LotteryActionEntry(
      plan: LotteryActionPlan(
        accountId: 123,
        roomId: 200,
        lotteryId: 1,
        lotteryKind: '天选',
        targetUid: target,
        action: LotteryActionKind.follow,
        endsAt: endsAt ?? _end,
      ),
      runId: 'relation_contract',
      createdAt: createdAt ?? _start,
      state: LotteryActionState.confirmed,
      cleanupAllowed: true,
    );

LotteryRelationObservation _relation(int attribute, DateTime at) =>
    LotteryRelationObservation.parse(
      {'attribute': attribute, 'mid': 42, 'mtime': 100},
      accountId: 123,
      targetUid: 42,
      at: at,
    )!;

LotteryActionLedger _ledger(LotteryActionEntry entry) => LotteryActionLedger(
      saved: {'version': 1, 'entries': [entry.toMap()]},
      write: (_) async {},
    );

LotteryFollowReferences _references() => LotteryFollowReferences(
      saved: {
        'version': 1,
        'references': [
          LotteryFollowReference(
            accountId: 123,
            roomId: 200,
            lotteryId: 1,
            kind: '天选',
            targetUid: 42,
            endsAt: _end,
          ).toMap(),
        ],
      },
      write: (_) async {},
    );

bool _canClean(LotteryFollowOwnership ownership, LotteryActionLedger ledger,
        {bool continuity = true}) =>
    ownership.canUnfollow(
      grant: LotteryActionGrant(
        accountId: 123,
        runId: 'relation_contract',
        isCurrent: () => true,
        unfollow: true,
      ),
      current: _relation(2, _cleanupAt),
      references: _references(),
      actions: ledger,
      now: _cleanupAt,
      // A synthetic policy input, never a production continuity source.
      continuityVerified: continuity,
    );

LotteryFollowOwnership _ownership() => LotteryFollowOwnership.establish(
      entry: _entry(),
      before: _relation(0, _start),
      after: _relation(2, _start.add(const Duration(seconds: 1))),
    )!;

void main() {
  test('restored exact receipt supports policy only with independent continuity', () {
    final ownership = _ownership();
    final ledger = _ledger(_entry());
    expect(ledger.storageFailed, false);
    expect(_canClean(ownership, ledger), true);
    expect(_canClean(ownership, ledger, continuity: false), false);
  });

  test('same deduplication key and run cannot substitute another target receipt', () {
    final source = _entry();
    final otherTarget = _entry(target: 43);
    expect(otherTarget.plan.key, source.plan.key);
    expect(otherTarget.runId, source.runId);
    final ledger = _ledger(otherTarget);
    expect(ledger.storageFailed, false);
    expect(_canClean(_ownership(), ledger), false);
  });

  test('same key and target cannot substitute another creation or deadline receipt', () {
    for (final substituted in [
      _entry(createdAt: _start.subtract(const Duration(seconds: 1))),
      _entry(endsAt: _end.add(const Duration(hours: 1))),
    ]) {
      final ledger = _ledger(substituted);
      expect(ledger.storageFailed, false);
      expect(_canClean(_ownership(), ledger), false,
          reason: 'Ownership must refer to the exact durable follow receipt');
    }
  });
}
