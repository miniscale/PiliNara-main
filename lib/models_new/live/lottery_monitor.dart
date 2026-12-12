import 'package:PiliPlus/models_new/live/lottery.dart';

/// A complete display snapshot; cancellation never exposes partial results.
class LotteryRoomRefresh {
  LotteryRoomRefresh._({
    required this.title,
    required List<LiveLottery> lotteries,
    required List<String> errors,
    required this.status,
    required this.checkedAt,
  }) : lotteries = List.unmodifiable(lotteries), errors = List.unmodifiable(errors);

  final String? title;
  final List<LiveLottery> lotteries;
  final List<String> errors;
  final String status;
  final DateTime checkedAt;

  /// Queries fail independently. Null means the page/room no longer accepts work.
  static Future<LotteryRoomRefresh?> load({
    required Future<String> Function() roomTitle,
    required Future<List<LiveLottery>> Function() summary,
    required Future<List<LiveLottery>> Function() redPockets,
    required bool Function() allowed,
    DateTime Function()? now,
  }) async {
    if (!allowed()) return null;
    final errors = <String>[];
    final detected = <LiveLottery>[];
    String? title;
    var successfulQueries = 0;
    try {
      final value = (await roomTitle()).trim();
      if (!allowed()) return null;
      if (value.isNotEmpty) title = value;
    } catch (error) {
      errors.add('房间信息：$error');
    }
    if (!allowed()) return null;
    try {
      final values = await summary();
      if (!allowed()) return null;
      detected.addAll(values);
      successfulQueries++;
    } catch (error) {
      errors.add('活动概览：$error');
    }
    if (!allowed()) return null;
    try {
      final values = await redPockets();
      if (!allowed()) return null;
      detected.addAll(values);
      successfulQueries++;
    } catch (error) {
      errors.add('红包列表：$error');
    }
    if (!allowed()) return null;
    final unique = <String, LiveLottery>{};
    for (final lottery in detected) {
      unique['${lottery.kind}:${lottery.id}'] = lottery;
    }
    final checkedAt = (now ?? DateTime.now)();
    final activeCount = unique.values.where((item) =>
      item.endsAt != null && item.endsAt!.isAfter(checkedAt)).length;
    final unknownCount = unique.values.where((item) => item.endsAt == null).length;
    final activityStatus = activeCount == 0 && unknownCount == 0
        ? '未发现未结束的活动'
        : '未结束 $activeCount 项，结束时间待确认 $unknownCount 项';
    return LotteryRoomRefresh._(
      title: title, lotteries: unique.values.toList(), errors: errors,
      status: successfulQueries == 0 ? '活动查询失败' : errors.isNotEmpty
          ? '部分查询失败；$activityStatus' : activityStatus,
      checkedAt: checkedAt,
    );
  }
}
