/// Saved preferences only. Neither this object nor importing it authorizes
/// platform permission prompts, system sending or participation.
enum LotteryReminderEvent { joined, won, failed, foundRed, foundAnchor, live }

class LotteryReminderSettings {
  const LotteryReminderSettings({this.joined = true, this.won = true,
      this.failed = true, this.foundRed = true, this.foundAnchor = false, this.live = true});

  final bool joined;
  final bool won;
  final bool failed;
  final bool foundRed;
  final bool foundAnchor;
  final bool live;

  static const labels = {
    LotteryReminderEvent.joined: '参与成功',
    LotteryReminderEvent.won: '确认中奖',
    LotteryReminderEvent.failed: '参与未完成',
    LotteryReminderEvent.foundRed: '发现人气红包',
    LotteryReminderEvent.foundAnchor: '发现天选',
    LotteryReminderEvent.live: '所选房间开播',
  };

  Map<String, bool> toMap() => {'joined': joined, 'won': won, 'failed': failed,
      'foundRed': foundRed, 'foundAnchor': foundAnchor, 'live': live};

  bool allows(LotteryReminderEvent event) => toMap()[event.name]!;

  LotteryReminderSettings withEvent(LotteryReminderEvent event, bool enabled) =>
      LotteryReminderSettings.fromMap({...toMap(), event.name: enabled});

  factory LotteryReminderSettings.fromMap(Object? value) {
    const defaults = LotteryReminderSettings();
    if (value is! Map || value.length != defaults.toMap().length ||
        value.keys.any((key) => !defaults.toMap().containsKey(key)) ||
        value.values.any((item) => item is! bool)) {
      throw const FormatException('提醒偏好无效或含不支持的字段');
    }
    return LotteryReminderSettings(joined: value['joined'] as bool, won: value['won'] as bool,
        failed: value['failed'] as bool, foundRed: value['foundRed'] as bool,
        foundAnchor: value['foundAnchor'] as bool, live: value['live'] as bool);
  }
}
