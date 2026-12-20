import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../core/log.dart';
import 'preferences_service.dart';

/// 本地通知服务 - 定时推送每日日报
///
/// 所有方法内部均做异常兜底：通知属于增强能力，
/// 失败时不能阻塞主流程（例如引导完成后的页面跳转）。
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;
    AppLog.enter(Layers.notify, 'initialize');
    try {
      tz.initializeTimeZones();
      // 中国大陆默认时区；如需精确定位请接入设备时区
      tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));

      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const iosInit = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      );
      await _plugin.initialize(
        const InitializationSettings(android: androidInit, iOS: iosInit),
      );
      _initialized = true;
      AppLog.exit(Layers.notify, 'initialize');
    } catch (e, st) {
      AppLog.fail(Layers.notify, 'initialize', e, st);
      rethrow;
    }
  }

  /// Android 13+ / iOS 通知权限申请（失败不影响主流程）
  Future<bool> requestPermission() async {
    return AppLog.trace<bool>(Layers.notify, 'requestPermission', () async {
      await initialize();
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final androidGranted = await android?.requestNotificationsPermission();
      final ios = _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      final iosGranted = await ios?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
      // Android 13 以下无需申请，视为已授权
      return androidGranted ?? iosGranted ?? true;
    }, detail: '默认授权');
  }

  /// 立即发送一条通知（生成日报完成后提示用户查看）
  Future<void> showReportReady(String title, String body) async {
    await AppLog.trace(Layers.notify, 'showReportReady', () async {
      await initialize();
      const androidDetails = AndroidNotificationDetails(
        'daily_report_channel',
        '日报推送',
        channelDescription: '每日个性化早晨日报提醒',
        importance: Importance.high,
        priority: Priority.high,
      );
      const details = NotificationDetails(
        android: androidDetails,
        iOS: DarwinNotificationDetails(),
      );
      await _plugin.show(0, title, body, details);
    });
  }

  /// 设置每日定时推送（时间由用户在引导页 / 设置页自定义）
  Future<bool> scheduleDailyReport({int hour = 8, int minute = 0}) async {
    try {
      return await AppLog.trace<bool>(
          Layers.notify, 'scheduleDailyReport', () async {
        await initialize();
        await cancelDailyReport();

        final now = tz.TZDateTime.now(tz.local);
        var scheduled = tz.TZDateTime(
            tz.local, now.year, now.month, now.day, hour, minute);
        if (!scheduled.isAfter(now)) {
          scheduled = scheduled.add(const Duration(days: 1));
        }

        // 静默模式：若目标时间落在静默时段内，顺延到静默结束时刻
        scheduled = await _shiftOutOfSilent(scheduled);

        const androidDetails = AndroidNotificationDetails(
          'daily_report_schedule_channel',
          '日报定时提醒',
          channelDescription: '每日定时生成并推送个性化日报',
          importance: Importance.high,
          priority: Priority.high,
        );
        const details = NotificationDetails(
          android: androidDetails,
          iOS: DarwinNotificationDetails(),
        );

        await _plugin.zonedSchedule(
          1, // 定时推送固定通知 id
          '你的早报已就绪 ☀️',
          '今天的个性化日报已生成，点击查看。',
          scheduled,
          details,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time, // 每日重复
        );
        return true;
      }, detail: '$hour:${minute.toString().padLeft(2, '0')}');
    } catch (e, st) {
      AppLog.fail(Layers.notify, 'scheduleDailyReport', e, st);
      return false;
    }
  }

  Future<void> cancelDailyReport() async {
    await AppLog.trace(Layers.notify, 'cancelDailyReport', () async {
      await _plugin.cancel(1);
    });
  }

  /// 若 [scheduled] 落在静默时段内，顺延至静默结束时刻
  Future<tz.TZDateTime> _shiftOutOfSilent(tz.TZDateTime scheduled) async {
    try {
      final enabled = await PreferencesService.instance.isSilentEnabled();
      final window = await PreferencesService.instance.getSilentWindow();
      if (!enabled || window == null) return scheduled;

      int minutesOf(DateTime t) => t.hour * 60 + t.minute;
      final s = PreferencesService.toMinutes(window.$1);
      final e = PreferencesService.toMinutes(window.$2);
      int cur = minutesOf(scheduled);

      bool inWindow(int m) =>
          s < e ? (m >= s && m < e) : (m >= s || m < e);

      if (!inWindow(cur)) return scheduled;

      // 顺延到静默结束时刻（若已过去，则次日同一时刻）
      var result = tz.TZDateTime(
          tz.local, scheduled.year, scheduled.month, scheduled.day, window.$2.hour, window.$2.minute);
      if (!result.isAfter(scheduled)) {
        result = result.add(const Duration(days: 1));
      }
      return result;
    } catch (_) {
      return scheduled;
    }
  }
}
