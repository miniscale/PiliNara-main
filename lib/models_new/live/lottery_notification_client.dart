import 'package:PiliPlus/models_new/live/lottery_reminder.dart';

enum LotteryNotificationStatus { ready, denied, unsupported }

/// Pure platform contract: a send never prompts for permission. Explicit UI
/// permission requests must finish before opting in, then recheck lifecycle.
class LotteryNotificationClient {
  LotteryNotificationClient({required this.supported, required this.invoke,
      required this.requestPermission});

  final bool supported;
  final Future<Object?> Function(String method, Map<String, Object>? arguments) invoke;
  final Future<bool> Function() requestPermission;

  Future<LotteryNotificationStatus> status() async {
    if (!supported) return LotteryNotificationStatus.unsupported;
    final value = await invoke('lotteryNotificationStatus', null);
    return switch (value) {
      'ready' => LotteryNotificationStatus.ready,
      'denied' => LotteryNotificationStatus.denied,
      _ => throw StateError('通知平台返回未知状态'),
    };
  }

  Future<LotteryNotificationStatus> authorize({required bool Function() allowed}) async {
    if (!allowed()) return LotteryNotificationStatus.denied;
    final current = await status();
    if (!allowed()) return LotteryNotificationStatus.denied;
    if (current == LotteryNotificationStatus.unsupported) return current;
    if (current == LotteryNotificationStatus.ready) return current;
    if (!allowed() || !await requestPermission() || !allowed()) return LotteryNotificationStatus.denied;
    final updated = await status();
    return allowed() ? updated : LotteryNotificationStatus.denied;
  }

  Future<bool> send(LotteryReminder reminder, {required bool Function() allowed}) async {
    if (!allowed()) return false;
    if (reminder.key.trim().isEmpty || reminder.key.length > 250 ||
        reminder.title.trim().isEmpty || reminder.title.length > 200 || reminder.body.length > 2000) {
      throw const FormatException('通知内容超过平台限制');
    }
    final current = await status();
    if (current != LotteryNotificationStatus.ready || !allowed()) return false;
    final response = await invoke('lotteryNotificationShow', {
      'key': reminder.key, 'title': reminder.title, 'body': reminder.body,
    });
    if (response == 'accepted') return true;
    if (response == 'denied' || response == 'cancelled') return false;
    // Unknown response is not evidence of success. No automatic retry here.
    throw StateError('通知发送结果待确认');
  }
}
