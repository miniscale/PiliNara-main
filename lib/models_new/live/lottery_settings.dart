/// Portable timing parameters only; this object never authorizes a write.
class LotteryParticipationSettings {
  const LotteryParticipationSettings({this.randomSeconds = 60, this.urgentSeconds = 30});
  static const numericFields = <String, ({String label, int min, int max, int initial})>{
    'randomSeconds': (label: '首次随机参与窗口（秒）', min: 0, max: 3600, initial: 60),
    'urgentSeconds': (label: '临期优先参与阈值（秒）', min: 5, max: 120, initial: 30),
  };
  final int randomSeconds;
  final int urgentSeconds;
  Map<String, Object> toMap() => {'randomSeconds': randomSeconds, 'urgentSeconds': urgentSeconds};
  factory LotteryParticipationSettings.fromMap(Object? value) {
    if (value is! Map || value.length != numericFields.length ||
        value.keys.any((key) => !numericFields.containsKey(key))) {
      throw const FormatException('参与时间设置结构无效');
    }
    for (final entry in numericFields.entries) {
      final number = value[entry.key];
      if (number is! int || number < entry.value.min || number > entry.value.max) {
        throw FormatException('${entry.value.label}须为 ${entry.value.min}–${entry.value.max} 的整数');
      }
    }
    return LotteryParticipationSettings(randomSeconds: value['randomSeconds'] as int,
      urgentSeconds: value['urgentSeconds'] as int);
  }
  factory LotteryParticipationSettings.fromInput(Map<String, String> input) {
    final values = <String, Object>{};
    for (final entry in numericFields.entries) {
      final text = input[entry.key]?.trim() ?? '';
      final number = RegExp(r'^\d+$').hasMatch(text) ? int.tryParse(text) : null;
      if (number == null) throw FormatException('${entry.value.label}请输入整数');
      values[entry.key] = number;
    }
    return LotteryParticipationSettings.fromMap(values);
  }
}

/// Portable discovery policy. These settings never authorize participation.
class LotteryDiscoverySettings {
  const LotteryDiscoverySettings({
    this.summarySeconds = 10,
    this.redSeconds = 60,
    this.readGapMs = 1500,
    this.reduceIdle = true,
    this.idleAfterSeconds = 600,
    this.idleSeconds = 240,
    this.reduceOffline = true,
    this.offlineSeconds = 240,
  });

  static const numericFields = <String, ({String label, int min, int max, int initial})>{
    'summarySeconds': (label: '天选概览周期（秒）', min: 5, max: 600, initial: 10),
    'redSeconds': (label: '红包列表周期（秒）', min: 10, max: 240, initial: 60),
    'readGapMs': (label: '自动读取间隔（毫秒）', min: 0, max: 10000, initial: 1500),
    'idleAfterSeconds': (label: '连续无活动多久后降频（秒）', min: 60, max: 600, initial: 600),
    'idleSeconds': (label: '闲置房间复查周期（秒）', min: 30, max: 600, initial: 240),
    'offlineSeconds': (label: '未开播房间复查周期（秒）', min: 30, max: 600, initial: 240),
  };

  final int summarySeconds;
  final int redSeconds;
  final int readGapMs;
  final bool reduceIdle;
  final int idleAfterSeconds;
  final int idleSeconds;
  final bool reduceOffline;
  final int offlineSeconds;

  Map<String, Object> toMap() => {
    'summarySeconds': summarySeconds,
    'redSeconds': redSeconds,
    'readGapMs': readGapMs,
    'idleAfterSeconds': idleAfterSeconds,
    'idleSeconds': idleSeconds,
    'offlineSeconds': offlineSeconds,
    'reduceIdle': reduceIdle,
    'reduceOffline': reduceOffline,
  };

  factory LotteryDiscoverySettings.fromMap(Object? value) {
    if (value is! Map || value.length != numericFields.length + 2 ||
        value.keys.any((key) => !numericFields.containsKey(key) &&
            key != 'reduceIdle' && key != 'reduceOffline')) {
      throw const FormatException('发现调度设置结构无效');
    }
    for (final entry in numericFields.entries) {
      final number = value[entry.key];
      final rule = entry.value;
      if (number is! int || number < rule.min || number > rule.max) {
        throw FormatException('${rule.label}须为 ${rule.min}–${rule.max} 的整数');
      }
    }
    if (value['reduceIdle'] is! bool || value['reduceOffline'] is! bool) {
      throw const FormatException('降频开关无效');
    }
    return LotteryDiscoverySettings(
      summarySeconds: value['summarySeconds'] as int,
      redSeconds: value['redSeconds'] as int,
      readGapMs: value['readGapMs'] as int,
      idleAfterSeconds: value['idleAfterSeconds'] as int,
      idleSeconds: value['idleSeconds'] as int,
      offlineSeconds: value['offlineSeconds'] as int,
      reduceIdle: value['reduceIdle'] as bool,
      reduceOffline: value['reduceOffline'] as bool,
    );
  }

  factory LotteryDiscoverySettings.fromInput(Map<String, String> input, {
    required bool reduceIdle, required bool reduceOffline,
  }) {
    final values = <String, Object>{'reduceIdle': reduceIdle, 'reduceOffline': reduceOffline};
    for (final entry in numericFields.entries) {
      final text = input[entry.key]?.trim() ?? '';
      final number = RegExp(r'^\d+$').hasMatch(text) ? int.tryParse(text) : null;
      if (number == null) throw FormatException('${entry.value.label}请输入整数');
      values[entry.key] = number;
    }
    return LotteryDiscoverySettings.fromMap(values);
  }
}
