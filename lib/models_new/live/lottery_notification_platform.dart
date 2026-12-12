import 'package:PiliPlus/models_new/live/lottery_notification_client.dart';

/// Selects only an implemented bridge; constructing a route performs no IO.
/// Native permission is requested only by the client's explicit authorize flow.
abstract final class LotteryNotificationPlatform {
  static LotteryNotificationClient create({
    required String operatingSystem,
    required Future<Object?> Function(String method, Map<String, Object>? arguments) androidInvoke,
    required Future<bool> Function() androidPermission,
    required Future<Object?> Function(String method, Map<String, Object>? arguments) appleInvoke,
  }) {
    final android = operatingSystem == 'android';
    final apple = operatingSystem == 'ios' || operatingSystem == 'macos';
    return LotteryNotificationClient(
      supported: android || apple,
      invoke: android ? androidInvoke : appleInvoke,
      requestPermission: android ? androidPermission : () async {
        final result = await appleInvoke('lotteryNotificationRequestPermission', null);
        if (result is! bool) throw StateError('通知授权返回未知结果');
        return result;
      },
    );
  }
}
