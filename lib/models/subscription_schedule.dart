import '../core/ids.dart';

/// 调度频率：手动 / 每日 / 每周。
enum ScheduleFrequency {
  manual('manual', '手动执行'),
  daily('daily', '每日定时'),
  weekly('weekly', '每周定时');

  const ScheduleFrequency(this.value, this.label);
  final String value;
  final String label;

  static ScheduleFrequency from(String? value) => switch (value) {
    'daily' => ScheduleFrequency.daily,
    'weekly' => ScheduleFrequency.weekly,
    _ => ScheduleFrequency.manual,
  };
}

/// 网络条件限制：不限网络 / 仅 WiFi。
enum NetworkRequirement {
  any('any', '不限网络'),
  wifi('wifi', '仅 WiFi');

  const NetworkRequirement(this.value, this.label);
  final String value;
  final String label;

  static NetworkRequirement from(String? value) =>
      value == 'wifi' ? NetworkRequirement.wifi : NetworkRequirement.any;
}

/// 调度执行时的网络状态（由宿主/平台上报；测试可直接传入）。
enum NetworkCondition { none, mobile, wifi }

/// 单个订阅（或其中某个来源）独立的调度配置。
///
/// `sourceId == null` 表示整个订阅；`sourceId != null` 表示仅调度该来源。
class SubscriptionSchedule {
  SubscriptionSchedule({
    String? scheduleId,
    required this.subscriptionId,
    this.sourceId,
    this.frequency = ScheduleFrequency.manual,
    this.minuteOfDay = 480,
    this.weekday,
    this.networkRequirement = NetworkRequirement.any,
    this.enabled = true,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) : scheduleId = scheduleId ?? newLocalId('sch'),
       createdAt = createdAt ?? DateTime.now(),
       updatedAt = updatedAt ?? DateTime.now();

  final String scheduleId;
  final String subscriptionId;
  final String? sourceId;
  final ScheduleFrequency frequency;

  /// 一天中的分钟数（0..1439），例如 09:30 = 570。
  final int minuteOfDay;

  /// 每周调度时的星期（1=周一 .. 7=周日）；每日/手动为 null。
  final int? weekday;
  final NetworkRequirement networkRequirement;
  final bool enabled;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isScheduled =>
      enabled &&
      frequency != ScheduleFrequency.manual &&
      (frequency != ScheduleFrequency.weekly || weekday != null);

  String get timeLabel =>
      '${(minuteOfDay ~/ 60).toString().padLeft(2, '0')}:'
      '${(minuteOfDay % 60).toString().padLeft(2, '0')}';

  String get weekdayLabel => switch (weekday) {
    1 => '周一',
    2 => '周二',
    3 => '周三',
    4 => '周四',
    5 => '周五',
    6 => '周六',
    7 => '周日',
    _ => '',
  };

  String get summary {
    if (!isScheduled) return '手动执行';
    final base = frequency == ScheduleFrequency.daily
        ? '每日 $timeLabel'
        : '每${weekdayLabel != '' ? weekdayLabel : '周'} $timeLabel';
    final network = networkRequirement == NetworkRequirement.wifi
        ? ' · 仅 WiFi'
        : '';
    return '$base$network';
  }

  void validate() {
    if (minuteOfDay < 0 || minuteOfDay > 1439) {
      throw const FormatException('调度时间必须在 0 到 1439 分钟之间');
    }
    if (frequency == ScheduleFrequency.weekly &&
        (weekday == null || weekday! < 1 || weekday! > 7)) {
      throw const FormatException('每周调度必须指定星期（1-7）');
    }
    if (frequency != ScheduleFrequency.weekly && weekday != null) {
      throw const FormatException('仅每周调度可以指定星期');
    }
  }

  /// 当前时间是否已到达当天/当周的调度时刻。
  bool isDueAt(DateTime now) {
    if (!isScheduled) return false;
    if (frequency == ScheduleFrequency.weekly && now.weekday != weekday) {
      return false;
    }
    return now.hour * 60 + now.minute >= minuteOfDay;
  }

  /// 用于防重复执行的时间槽：每日按日期、每周按周一日期。
  String? slotFor(DateTime now) {
    if (frequency == ScheduleFrequency.manual) return null;
    if (frequency == ScheduleFrequency.weekly) {
      final monday = DateTime(
        now.year,
        now.month,
        now.day,
      ).subtract(Duration(days: now.weekday - 1));
      return 'W:${_dateKey(monday)}';
    }
    return 'D:${_dateKey(now)}';
  }

  static String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  SubscriptionSchedule copyWith({
    String? sourceId,
    ScheduleFrequency? frequency,
    int? minuteOfDay,
    int? weekday,
    bool clearWeekday = false,
    NetworkRequirement? networkRequirement,
    bool? enabled,
    DateTime? updatedAt,
  }) => SubscriptionSchedule(
    scheduleId: scheduleId,
    subscriptionId: subscriptionId,
    sourceId: sourceId ?? this.sourceId,
    frequency: frequency ?? this.frequency,
    minuteOfDay: minuteOfDay ?? this.minuteOfDay,
    weekday: clearWeekday ? null : (weekday ?? this.weekday),
    networkRequirement: networkRequirement ?? this.networkRequirement,
    enabled: enabled ?? this.enabled,
    createdAt: createdAt,
    updatedAt: updatedAt ?? DateTime.now(),
  );

  Map<String, Object?> toMap() => {
    'schedule_id': scheduleId,
    'subscription_id': subscriptionId,
    'source_id': sourceId,
    'frequency': frequency.value,
    'minute_of_day': minuteOfDay,
    'weekday': weekday,
    'network_requirement': networkRequirement.value,
    'enabled': enabled ? 1 : 0,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
  };

  factory SubscriptionSchedule.fromMap(Map<String, Object?> map) {
    final frequency = ScheduleFrequency.from(map['frequency'] as String?);
    return SubscriptionSchedule(
      scheduleId: map['schedule_id'] as String,
      subscriptionId: map['subscription_id'] as String,
      sourceId: map['source_id'] as String?,
      frequency: frequency,
      minuteOfDay: map['minute_of_day'] as int? ?? 480,
      weekday: map['weekday'] as int?,
      networkRequirement: NetworkRequirement.from(
        map['network_requirement'] as String?,
      ),
      enabled: (map['enabled'] as int? ?? 1) == 1,
      createdAt: DateTime.parse(map['created_at'] as String),
      updatedAt: DateTime.parse(map['updated_at'] as String),
    );
  }
}
