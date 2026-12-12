import 'package:PiliPlus/models_new/live/lottery_rooms.dart';
import 'package:PiliPlus/models_new/live/lottery_activity.dart';
import 'package:PiliPlus/models_new/live/lottery_session.dart';
import 'package:PiliPlus/models_new/live/lottery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final at = DateTime.utc(2026, 12, 11);
  const activity = LiveLottery(id: 99, kind: '天选', prize: '', requirement: '');
  LotteryParticipation record({int account = 1, int room = 200, int? alias, int lot = 99,
      String kind = '天选', LotteryParticipationState state = LotteryParticipationState.unknown}) =>
    LotteryParticipation(accountId: account, roomId: room, requestedRoomId: alias,
      lotteryId: lot, kind: kind, prize: '', createdAt: at, endsAt: at.add(const Duration(minutes: 10)),
      state: state, message: 'preserved intent');

  test('room resolution accepts agreeing canonical identities only', () {
    final resolution = LotteryRoomResolution.fromRoomInit(
      {'room_id': '00200', 'real_room_id': 200, 'roomid': '200', 'short_id': 10}, 10, at)!;
    expect(resolution.canonicalFor(10, at), 200);
    for (final value in <Object?>[null, 0, -1, 200.0, true, ' 200', '2e2', '9007199254740992']) {
      expect(LotteryRoomResolution.fromRoomInit({'room_id': value}, 10, at), isNull);
      expect(LotteryRoomResolution.fromRoomInit({'room_id': 200, 'real_room_id': value}, 10, at), isNull);
    }
    expect(LotteryRoomResolution.fromRoomInit({'room_id': 200, 'roomid': 201}, 10, at), isNull);
    expect(LotteryRoomResolution.fromRoomInit({'short_id': 10, 'title': 'same'}, 10, at), isNull);
    expect(LotteryRoomResolution.fromRoomInit({'room_id': 200}, 0, at), isNull);
  });

  test('room resolution cannot cross inputs expiry or a clock rollback', () {
    final resolution = LotteryRoomResolution.fromRoomInit({'room_id': 200}, 10, at)!;
    expect(resolution.canonicalFor(11, at), isNull);
    expect(resolution.canonicalFor(10, at.add(const Duration(seconds: 299))), 200);
    expect(resolution.canonicalFor(10, at.add(const Duration(minutes: 5))), isNull);
    expect(resolution.canonicalFor(10, at.subtract(const Duration(seconds: 1))), isNull);
  });

  test('live status retains independently verified identity without guessing missing identity', () {
    final sample = LotteryLiveObservation.parse({'live_status': 1, 'room_id': 200}, at,
      requestedRoomId: 10);
    expect(sample.roomIdentity!.canonicalFor(10, at), 200);
    final conflict = LotteryLiveObservation.parse({'live_status': 1, 'room_id': 200, 'roomid': 201}, at,
      requestedRoomId: 10);
    expect(conflict.status, 1);
    expect(conflict.roomIdentity, isNull);
    expect(LotteryLiveObservation.parse({'live_status': 1}, at, requestedRoomId: 10).roomIdentity, isNull);
    expect(() => LotteryLiveObservation.parse({'room_id': 200}, at, requestedRoomId: 10), throwsFormatException);
  });

  test('fresh canonical evidence links all legacy records without changing their durable identities', () {
    final legacy = record();
    final snapshot = legacy.toMap();
    for (final alias in [10, 20, 30, 200]) {
      final resolution = LotteryRoomResolution.fromRoomInit({'room_id': 200}, alias, at)!;
      expect(legacy.matchesActivity(accountId: 1, roomId: alias, lottery: activity,
        canonicalRoomId: resolution.canonicalFor(alias, at)), isTrue);
    }
    expect(legacy.toMap(), snapshot);
    expect(legacy.key, '1:200:天选:99');
    expect(legacy.matchesActivity(accountId: 1, roomId: 10, lottery: activity), isFalse);
  });

  test('resolved aliases cannot cross accounts types activities or obsolete input mappings', () {
    for (final wrong in [record(account: 2), record(room: 201), record(lot: 100), record(kind: '人气红包')]) {
      expect(wrong.matchesActivity(accountId: 1, roomId: 10, lottery: activity, canonicalRoomId: 200), isFalse);
    }
    final obsolete = record(alias: 10);
    expect(obsolete.matchesActivity(accountId: 1, roomId: 10, lottery: activity), isTrue);
    expect(obsolete.matchesActivity(accountId: 1, roomId: 10, lottery: activity, canonicalRoomId: 201), isFalse);
  });

  test('canonical history prevents idle downgrade but unrelated or final histories do not', () async {
    final session = LotterySession(persist: (_) async {}, records: [record(), record(room: 201, alias: 10)]);
    expect(session.hasRunningInRoom(accountId: 1, roomId: 30, canonicalRoomId: 200, at: at), isTrue);
    expect(session.hasRunningInRoom(accountId: 2, roomId: 30, canonicalRoomId: 200, at: at), isFalse);
    expect(session.hasRunningInRoom(accountId: 1, roomId: 10, canonicalRoomId: 202, at: at), isFalse);
    expect(session.hasRunningInRoom(accountId: 1, roomId: 30, canonicalRoomId: 200,
      at: at.add(const Duration(minutes: 10))), isFalse);
    final finalOnly = LotterySession(persist: (_) async {}, records: [record(state: LotteryParticipationState.won)]);
    expect(finalOnly.hasRunningInRoom(accountId: 1, roomId: 30, canonicalRoomId: 200, at: at), isFalse);
    final room = LotteryRoomActivity()..observation = LotteryLiveObservation(0, at);
    room.update(now: at, complete: true,
      running: session.hasRunningInRoom(accountId: 1, roomId: 30, canonicalRoomId: 200, at: at));
    expect(room.frequency, LotteryRoomFrequency.normal);
  });

  test('legacy rooms default enabled while explicit malformed flags fail closed', () {
    expect(LotteryRoomConfig.restore([{'id': '1'}]).single.enabled, isTrue);
    expect(LotteryRoomConfig.restore([{'id': '1', 'enabled': true}]).single.enabled, isTrue);
    for (final flag in <Object?>[false, null, 'true', 1, []]) {
      expect(LotteryRoomConfig.restore([{'id': '1', 'enabled': flag}]).single.enabled,
          isFalse, reason: '$flag');
    }
    expect(LotteryRoomConfig.restore([
      {'id': '10', 'enabled': false}, {'id': '0010', 'enabled': true},
    ]).single.enabled, isFalse);
  });

  test('room toggles invalidate old work without affecting other rooms', () {
    final room = LotteryRoomRunState();
    final other = LotteryRoomRunState();
    final captured = room.generation;
    room.setEnabled(false);
    expect(room.allows(captured), isFalse);
    expect(room.allows(room.generation), isFalse);
    room.setEnabled(true);
    expect(room.allows(captured), isFalse);
    expect(room.allows(room.generation), isTrue);
    expect(other.allows(0), isTrue);
  });

  test('restored disabled rooms and repeated toggles preserve cancellation', () {
    final room = LotteryRoomRunState(enabled: false);
    expect(room.allows(0), isFalse);
    room.setEnabled(false);
    expect(room.generation, 0);
    room.setEnabled(true);
    final captured = room.generation;
    room.setEnabled(true);
    expect(room.allows(captured), isTrue);
    room.setEnabled(false);
    room.setEnabled(true);
    expect(room.allows(captured), isFalse);
  });

  test('room input keeps decimal normalization', () {
    for (final value in ['10', '0010', ' 0010\n']) {
      expect(LotteryRoomConfig.parseInput(value), '10');
    }
  });

  test('direct live URLs normalize room identity and ignore tracking data', () {
    for (final value in [
      'https://live.bilibili.com/0010',
      'http://live.bilibili.com/10/',
      'live.bilibili.com/0010?from=share',
      'https://LIVE.BILIBILI.COM/10?room_id=20#30',
      '  https://live.bilibili.com/0010/?from=share#live  ',
    ]) {
      expect(LotteryRoomConfig.parseInput(value), '10', reason: value);
    }
  });

  test('unrelated hosts, credentials and explicit ports are rejected', () {
    for (final value in [
      'https://live.bilibili.com.example.org/10',
      'https://example.org/live.bilibili.com/10',
      'https://live.bilibili.com@evil.example/10',
      'https://user@live.bilibili.com/10',
      'https://live.bilibili.com:443/10',
      'https://b23.tv/10',
      'https://www.bilibili.com/10',
    ]) {
      expect(LotteryRoomConfig.parseInput(value), isNull, reason: value);
    }
  });

  test('only direct decimal room paths are accepted', () {
    for (final path in [
      '', '/', '/0', '/-10', '/+10', '/10.0', '/1e1', '/0x10',
      '/10/20', '//10', '/blanc/10', '/%31%30', '/１0',
      '/20/../10', '/./10', '/10/.', '/10//',
      '/99999999999999999999999999999',
    ]) {
      expect(LotteryRoomConfig.parseInput('https://live.bilibili.com$path'),
          isNull, reason: path);
    }
  });

  test('malformed addresses and pasted share prose are rejected', () {
    for (final value in [
      '', ' ', '0', '1 0', 'ftp://live.bilibili.com/10',
      '//live.bilibili.com/10', 'https://[invalid/10',
      'https://live.bilibili.com/1 0',
      '看看这个直播间 https://live.bilibili.com/10',
      'https://live.bilibili.com/10\nhttps://live.bilibili.com/20',
    ]) {
      expect(LotteryRoomConfig.parseInput(value), isNull, reason: value);
    }
  });

  test('URL and number inputs share duplicate identity without relaxing restore', () {
    final id = LotteryRoomConfig.parseInput('https://live.bilibili.com/0010');
    final rooms = LotteryRoomConfig.restore([
      {'id': '10', 'title': 'first'},
      {'id': id, 'title': 'duplicate'},
      {'id': 'https://live.bilibili.com/20'},
    ]);
    expect(rooms.length, 1);
    expect(rooms.single.id, '10');
    expect(rooms.single.title, 'first');
    expect(LotteryRoomConfig.parseId('https://live.bilibili.com/20'), isNull);
  });

  test('manual and saved decimal room identities share normalization', () {
    for (final value in <Object>[10, '10', '0010', ' 0010\n']) {
      expect(LotteryRoomConfig.parseId(value), '10');
      expect(LotteryRoomConfig.restore([{'id': value}]).single.id, '10');
    }
  });

  test('invalid, fractional, signed and non-decimal room values are rejected', () {
    for (final value in <Object?>[
      null, true, false, 0, -10, 10.0, 0.1, double.nan, double.infinity,
      '', ' ', '0', '0000', '-10', '+10', '1e1', '0x10', '10.0',
      '１0', '١٠', '1 0', '99999999999999999999999999999', [], {},
    ]) {
      expect(LotteryRoomConfig.parseId(value), isNull, reason: '$value');
      expect(LotteryRoomConfig.restore([{'id': value}]), isEmpty);
    }
  });

  test('corrupt settings do not hide valid rooms or coerce invalid titles', () {
    for (final saved in <Object?>[null, false, 10, {}, '10']) {
      expect(LotteryRoomConfig.restore(saved), isEmpty);
    }
    final rooms = LotteryRoomConfig.restore([
      null, [], '10', {}, {'id': 'invalid'},
      {'id': 10, 'title': '直播间 A', 'status': 'stale', 'lastChecked': 'bad date'},
      {'id': 20, 'title': <String>[]},
      {'id': 30, 'title': null},
    ]);
    expect(rooms.map((room) => room.id), ['10', '20', '30']);
    expect(rooms.map((room) => room.title), ['直播间 A', '', '']);
  });

  test('canonical duplicates retain first title and original room order', () {
    final source = [
      {'id': '0020', 'title': 'first'},
      {'id': ' 20 ', 'title': 'duplicate'},
      {'id': '10', 'title': 'second'},
      {'id': 20, 'title': 'duplicate integer'},
    ];
    final rooms = LotteryRoomConfig.restore(source);
    expect(rooms.map((room) => room.id), ['20', '10']);
    expect(rooms.map((room) => room.title), ['first', 'second']);
    expect(source.first['id'], '0020');
    expect(source.length, 4);
  });

  test('restoring is repeatable without mutating or aliasing stored settings', () {
    final source = [{'id': '0010', 'title': 'old'}];
    final first = LotteryRoomConfig.restore(source);
    source.single['title'] = 'new';
    expect(first.single.title, 'old');
    expect(LotteryRoomConfig.restore(source).single.title, 'new');
    final resaved = [for (final room in first) {'id': room.id, 'title': room.title}];
    expect(LotteryRoomConfig.restore(resaved).single.id, first.single.id);
    expect(LotteryRoomConfig.restore(resaved).single.title, first.single.title);
  });
}
