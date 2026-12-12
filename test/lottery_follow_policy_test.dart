import 'dart:async';

import 'package:PiliPlus/models_new/live/lottery_action_ledger.dart';
import 'package:PiliPlus/models_new/live/lottery_follow_policy.dart';
import 'package:flutter_test/flutter_test.dart';

final start = DateTime.utc(2026, 12, 11, 8);
final end = start.add(const Duration(minutes: 1));
LotteryActionEntry entry({bool cleanup = true, LotteryActionState state = LotteryActionState.confirmed,
    LotteryActionKind action = LotteryActionKind.follow, int account = 123, int id = 1}) =>
  LotteryActionEntry(plan: LotteryActionPlan(accountId: account, roomId: 200, lotteryId: id,
    lotteryKind: '天选', targetUid: 42, action: action, endsAt: end), runId: 'run_1',
    createdAt: start, state: state, cleanupAllowed: cleanup);
LotteryRelationObservation relation({int account = 123, int target = 42,
  int attr = 2, int? mtime = 100, DateTime? at}) => LotteryRelationObservation.parse({
    'attribute': attr, if (mtime != null) 'mtime': mtime, 'mid': target},
    accountId: account, targetUid: target, at: at ?? start)!;
LotteryFollowReference reference({int account = 123, int id = 1, int target = 42, DateTime? endsAt}) =>
  LotteryFollowReference(accountId: account, roomId: 200, lotteryId: id, kind: '天选',
    targetUid: target, endsAt: endsAt);
LotteryActionGrant permission({int account = 123, String run = 'run_1', bool unfollow = true, bool current = true}) =>
  LotteryActionGrant(accountId: account, runId: run, isCurrent: () => current, unfollow: unfollow);
LotteryFollowReferences refs(List<LotteryFollowReference> values) => LotteryFollowReferences(
  saved: {'version': 1, 'references': [for (final value in values) value.toMap()]}, write: (_) async {});
LotteryActionLedger ledger([List<LotteryActionEntry>? values]) => LotteryActionLedger(
  saved: {'version': 1, 'entries': [for (final value in values ?? [entry()]) value.toMap()]}, write: (_) async {});
LotteryFollowOwnership owned() => LotteryFollowOwnership.establish(entry: entry(),
  before: relation(attr: 0), after: relation(at: start.add(const Duration(seconds: 1))))!;

void main() {
  test('only strict known attributes bind requested account target with fresh observations', () {
    for (final attr in [0, 1, 2, 6, 128, '0', '2']) {
      expect(LotteryRelationObservation.parse({'attribute': attr}, accountId: 123, targetUid: 42, at: start), isNotNull);
    }
    for (final data in <Map>[
      {}, {'attribute': 2.0}, {'attribute': null}, {'attribute': 3}, {'attribute': ' 2'},
      {'attribute': 2, 'mid': 43}, {'attribute': 2, 'mid': 42, 'fid': 43},
      {'attribute': 2, 'mtime': -1}, {'attribute': 2, 'mtime': 'bad'}, {'attribute': 2, 'mtime': 1.5},
    ]) {
      expect(LotteryRelationObservation.parse(data, accountId: 123, targetUid: 42, at: start), isNull);
    }
    expect(relation(attr: 128).canFollow, false);
    expect(relation(attr: 0).canFollow, true);
    expect(relation().fresh(start.subtract(const Duration(microseconds: 1))), false);
    expect(relation().fresh(start.add(const Duration(seconds: 30))), false);
  });
  test('relation numeric fields reject trailing newlines and nondecimal text', () {
    for (final field in ['attribute', 'mid', 'fid', 'mtime']) {
      final valid = field == 'attribute' ? '2' : field == 'mtime' ? '100' : '42';
      for (final invalid in ['$valid\n', '$valid\r\n', ' $valid', '$valid ', '+$valid', '${valid}e0', '２']) {
        final data = <String, Object>{'attribute': 2, 'mid': 42, 'fid': 42, 'mtime': 100, field: invalid};
        expect(LotteryRelationObservation.parse(data, accountId: 123, targetUid: 42, at: start),
          isNull, reason: '$field must reject ${invalid.codeUnits}');
      }
      final data = <String, Object>{'attribute': 2, 'mid': 42, 'fid': 42, 'mtime': 100, field: valid};
      expect(LotteryRelationObservation.parse(data, accountId: 123, targetUid: 42, at: start), isNotNull);
    }
  });
  test('preexisting relations unknown follow and opt-in after creation never establish ownership', () {
    for (final value in [entry(cleanup: false), entry(state: LotteryActionState.unknown),
      entry(state: LotteryActionState.intent), entry(state: LotteryActionState.rejected),
      entry(action: LotteryActionKind.unfollow)]) {
      expect(LotteryFollowOwnership.establish(entry: value, before: relation(attr: 0), after: relation()), isNull);
    }
    for (final before in [relation(), relation(attr: 128), relation(attr: 0, target: 43),
      relation(attr: 0, account: 456), relation(attr: 0, at: start.subtract(const Duration(seconds: 30)))]) {
      expect(LotteryFollowOwnership.establish(entry: entry(), before: before, after: relation()), isNull);
    }
    expect(owned().follow.cleanupAllowed, true);
  });
  test('stale postcheck wrong identity nonfollow or reverse time cannot claim a new relation', () {
    for (final after in [relation(attr: 0), relation(target: 43), relation(account: 456),
      relation(at: start.subtract(const Duration(seconds: 1))), relation(at: start.add(const Duration(seconds: 30)))]) {
      expect(LotteryFollowOwnership.establish(entry: entry(), before: relation(attr: 0), after: after), isNull);
    }
  });
  test('matching relation timestamp alone never authorizes cleanup without continuity evidence', () {
    final now = end.add(const Duration(seconds: 5));
    expect(owned().canUnfollow(grant: permission(), current: relation(at: now),
      references: refs([reference(endsAt: end)]), actions: ledger(), now: now), false);
    expect(owned().canUnfollow(grant: permission(), current: relation(at: now),
      references: refs([reference(endsAt: end)]), actions: ledger(), now: now, continuityVerified: true), true);
  });
  test('every related activity must end with cooldown unknown references cannot be ignored', () {
    final now = end.add(const Duration(seconds: 5));
    bool check(List<LotteryFollowReference> refs, {DateTime? time}) => owned().canUnfollow(
      grant: permission(), current: relation(at: time ?? now), references: LotteryFollowReferences(
        saved: {'version': 1, 'references': [for (final ref in refs) ref.toMap()]}, write: (_) async {}),
      actions: ledger(), now: time ?? now, continuityVerified: true);
    expect(check([]), false);
    expect(check([reference(endsAt: end)], time: now.subtract(const Duration(microseconds: 1))), false);
    expect(check([reference(endsAt: end), reference(id: 2)]), false);
    expect(check([reference(endsAt: end), reference(id: 2, endsAt: now)]), false);
    expect(check([reference(endsAt: end), reference(account: 456), reference(id: 2, target: 43)]), true);
    expect(check([reference(endsAt: end), reference(id: 2, endsAt: end)]), true);
  });
  test('grant change external relation signal and any prior unfollow intent relinquish automatic cleanup', () {
    final now = end.add(const Duration(seconds: 5));
    bool check({LotteryActionGrant? grant, LotteryRelationObservation? current, List<LotteryActionEntry>? actions}) =>
      owned().canUnfollow(grant: grant ?? permission(), current: current ?? relation(at: now),
        references: refs([reference(endsAt: end)]), actions: ledger(actions), now: now, continuityVerified: true);
    for (final grant in [permission(account: 456), permission(run: 'new_run'), permission(unfollow: false), permission(current: false)]) {
      expect(check(grant: grant), false);
    }
    for (final observed in [relation(attr: 6, at: now), relation(attr: 0, at: now), relation(mtime: 101, at: now),
      relation(mtime: null, at: now), relation(account: 456, at: now), relation(at: start)]) {
      expect(check(current: observed), false);
    }
    for (final state in LotteryActionState.values) {
      expect(check(actions: [entry(), entry(action: LotteryActionKind.unfollow, state: state)]), false);
    }
    expect(check(actions: [entry(), entry(id: 2)]), false);
  });
  test('reference persistence preserves unknown deadlines extensions conflicts and failed saves', () async {
    final writes = <Map<String, Object>>[];
    final book = LotteryFollowReferences(write: (snapshot) async { writes.add(snapshot); });
    await book.track(reference(endsAt: end));
    await book.track(reference(endsAt: start));
    expect(writes.length, 1); expect(book.entries.single.endsAt, end);
    await book.track(reference(endsAt: end.add(const Duration(minutes: 1))));
    expect(writes.length, 2);
    await book.track(reference()); await book.track(reference(endsAt: end));
    expect(book.entries.single.endsAt, isNull); expect(writes.length, 3);
    final restored = LotteryFollowReferences(saved: book.snapshot(), write: (_) async {});
    expect(restored.entries.single.endsAt, isNull);
    await expectLater(book.track(reference(target: 43, endsAt: end)), throwsStateError);
    expect(book.storageFailed, true);
    final failed = LotteryFollowReferences(write: (_) async => throw StateError('disk'));
    await expectLater(failed.track(reference(endsAt: end)), throwsStateError);
    expect(failed.storageFailed, true); expect(failed.entries.length, 1);
    await expectLater(failed.track(reference(id: 2, endsAt: end)), throwsStateError);
  });
  test('in-flight extension blocks cleanup and concurrent tracking until durable completion', () async {
    final saved = Completer<void>();
    final writes = <Map<String, Object>>[];
    final book = LotteryFollowReferences(saved: refs([reference(endsAt: end)]).snapshot(),
      write: (snapshot) { writes.add(snapshot); return saved.future; });
    final later = end.add(const Duration(minutes: 1));
    final pending = book.track(reference(endsAt: later));
    bool cleanup(DateTime at) => owned().canUnfollow(grant: permission(),
      current: relation(at: at), references: book, actions: ledger(), now: at,
      continuityVerified: true);
    expect(book.busy, true);
    expect(cleanup(later.add(const Duration(seconds: 5))), false);
    await expectLater(book.track(reference(id: 2, endsAt: end)), throwsStateError);
    expect(writes.length, 1); expect(book.entries.single.endsAt, later);
    saved.complete(); await pending;
    expect(book.busy, false); expect(book.storageFailed, false);
    expect(cleanup(end.add(const Duration(seconds: 5))), false);
    expect(cleanup(later.add(const Duration(seconds: 5))), true);
    final restored = LotteryFollowReferences(saved: writes.single, write: (_) async {});
    expect(restored.entries.single.endsAt!.isAtSameMomentAs(later), true);
  });
  test('failed unknown-deadline save retains protection and restored snapshot stays conservative', () async {
    final saved = Completer<void>();
    Map<String, Object>? attempted;
    final book = LotteryFollowReferences(saved: refs([reference(endsAt: end)]).snapshot(),
      write: (snapshot) { attempted = snapshot; return saved.future; });
    final pending = book.track(reference());
    final failure = expectLater(pending, throwsStateError);
    saved.completeError(StateError('disk failure'));
    await failure;
    expect(book.storageFailed, true); expect(book.busy, false);
    expect(book.entries.single.endsAt, isNull);
    await expectLater(book.track(reference(endsAt: end)), throwsStateError);
    final restored = LotteryFollowReferences(saved: attempted, write: (_) async {});
    expect(restored.storageFailed, false); expect(restored.entries.single.endsAt, isNull);
    await restored.track(reference(endsAt: end));
    final now = end.add(const Duration(days: 1));
    for (final references in [book, restored]) {
      expect(owned().canUnfollow(grant: permission(), current: relation(at: now),
        references: references, actions: ledger(), now: now, continuityVerified: true), false);
    }
  });
  test('damaged reference snapshots reject atomically and failed storage blocks cleanup', () {
    final row = reference(endsAt: end).toMap();
    for (final saved in <Object>[{}, {'version': 1.0, 'references': []},
      {'version': 1, 'references': [row, row]}, {'version': 1, 'references': [row, {...row, 'targetUid': '42'}]}]) {
      final book = LotteryFollowReferences(saved: saved, write: (_) async {});
      expect(book.storageFailed, true); expect(book.entries, isEmpty);
      final now = end.add(const Duration(seconds: 5));
      expect(owned().canUnfollow(grant: permission(), current: relation(at: now), references: book,
        actions: ledger(), now: now, continuityVerified: true), false);
    }
  });
  test('cleanup consent persists from intent time and legacy action records cannot gain consent', () async {
    final ledger = LotteryActionLedger(now: () => start, write: (_) async {});
    final recorded = await ledger.execute(plan: entry().plan,
      grant: LotteryActionGrant(accountId: 123, runId: 'run_1', isCurrent: () => true, follow: true),
      allowed: () => true, send: (_) async => LotteryActionState.confirmed);
    expect(recorded.cleanupAllowed, false);
    final existing = await ledger.execute(plan: entry().plan,
      grant: LotteryActionGrant(accountId: 123, runId: 'run_2', isCurrent: () => true, follow: true, unfollow: true),
      allowed: () => true, send: (_) async => fail('second follow'));
    expect(existing.cleanupAllowed, false);
    final legacy = entry().toMap()..remove('cleanupAllowed');
    final restored = LotteryActionLedger(now: () => start,
      saved: {'version': 1, 'entries': [legacy]}, write: (_) async {});
    expect(restored.storageFailed, false); expect(restored.entries.single.cleanupAllowed, false);
    final current = LotteryActionLedger(now: () => start,
      saved: {'version': 1, 'entries': [entry().toMap()]}, write: (_) async {});
    expect(current.entries.single.cleanupAllowed, true);
  });
}
