import 'dart:io';

import 'package:flutter/services.dart';
import 'package:PiliPlus/models_new/live/lottery_notification_platform.dart';
import 'package:PiliPlus/utils/permission_handler.dart';
import 'package:PiliPlus/utils/utils.dart';

/// Platform wiring only. Creating the client performs no native operations.
abstract final class LotteryNotifications {
  static const _apple = MethodChannel('com.example.pilinara/lottery_notifications');
  static final client = LotteryNotificationPlatform.create(
    operatingSystem: Platform.operatingSystem,
    androidInvoke: (method, arguments) => Utils.channel.invokeMethod<Object?>(method, arguments),
    androidPermission: () async => (await Permission.notification.request()).isGranted,
    appleInvoke: (method, arguments) => _apple.invokeMethod<Object?>(method, arguments),
  );
}
