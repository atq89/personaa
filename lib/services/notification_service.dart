import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'app_i18n.dart';

class NotificationService {
  FlutterLocalNotificationsPlugin? _plugin;
  bool _initialized = false;

  /// Native side: Android alarms that post the notification AND read it aloud with the
  /// screen locked (the app's own timers are paused by Android once the phone locks).
  static const MethodChannel _native = MethodChannel('personal_assistant/notifications');

  static bool get _canUseNative => !kIsWeb && Platform.isAndroid;

  /// 1 = armed natively, 2 = already fired (do not repeat), 0 = unavailable.
  Future<int> scheduleVoiceAlarm({
    required int id,
    required DateTime at,
    required String title,
    required String body,
    required String spoken,
    bool daily = false,
  }) async {
    if (!_canUseNative) return 0;
    try {
      return await _native.invokeMethod<int>('scheduleVoiceAlarm', {
            'id': id,
            'atMillis': at.millisecondsSinceEpoch,
            'title': title,
            'body': body,
            'spoken': spoken,
            'daily': daily,
          }) ??
          0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  /// True when the native alarm will (or just did) take care of this alert, so the in-app
  /// timer must not announce it a second time. An alarm that is more than 45 s late is
  /// treated as lost and the in-app timer covers for it.
  Future<bool> nativeHandles(int id) async {
    if (!_canUseNative) return false;
    try {
      final st = await _native.invokeMapMethod<String, dynamic>('voiceAlarmState', {'id': id});
      if (st == null) return false;
      final firedAgo = (st['firedAgoMs'] as num?)?.toInt() ?? -1;
      if (firedAgo >= 0 && firedAgo < 10 * 60 * 1000) return true;
      final armed = st['armed'] == true;
      final at = (st['at'] as num?)?.toInt() ?? 0;
      return armed && at > DateTime.now().millisecondsSinceEpoch - 45000;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Tells the native alarms whether to speak (voice switch, quiet hours, sleep window).
  Future<void> setVoiceConfig({
    required bool voice,
    required bool quiet,
    required String sleepStart,
    required String sleepEnd,
  }) async {
    if (!_canUseNative) return;
    try {
      await _native.invokeMethod('setVoiceAlarmConfig', {
        'voice': voice,
        'quiet': quiet,
        'sleepStart': sleepStart,
        'sleepEnd': sleepEnd,
      });
    } on MissingPluginException {
      // Ignore in tests.
    } on PlatformException {
      // Ignore.
    }
  }

  Future<void> init() async {
    if (_initialized) return;
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    try {
      tz_data.initializeTimeZones();
      final plugin = FlutterLocalNotificationsPlugin();
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const iosInit = DarwinInitializationSettings();
      await plugin.initialize(
        const InitializationSettings(android: androidInit, iOS: iosInit),
      );
      _plugin = plugin;
      _initialized = true;
    } on MissingPluginException {
      // Ignore in headless tests.
    } on PlatformException {
      // Ignore if platform channels unavailable.
    }
  }

  Future<void> scheduleDailyReminder({
    required int id,
    required String title,
    required String body,
    required String timeHhmm,
  }) async {
    await init();
    if (!_initialized) return;
    final parts = timeHhmm.split(':');
    final hour = (int.tryParse(parts.isNotEmpty ? parts[0].trim() : '') ?? 9).clamp(0, 23).toInt();
    final minute = (int.tryParse(parts.length > 1 ? parts[1].trim() : '') ?? 0).clamp(0, 59).toInt();
    // tz.local is UTC unless a location is set, so build the wall-clock time in
    // the phone's own zone first and hand the plugin the equivalent UTC instant.
    final nowLocal = DateTime.now();
    var localTarget = DateTime(nowLocal.year, nowLocal.month, nowLocal.day, hour, minute);
    if (!localTarget.isAfter(nowLocal)) {
      localTarget = localTarget.add(const Duration(days: 1));
    }
    // Preferred: a native alarm that speaks the reminder even with the screen locked.
    final cleanTitle = title.replaceFirst(RegExp(r'^Personaa\s*(\[[^\]]*\])?\s*:?\s*'), '').trim();
    final spoken = cleanTitle.isEmpty || title == 'Personaa Reminder'
        ? AppI18n.t('Reminder: $body', 'تذكير: $body')
        : AppI18n.t('Reminder: $cleanTitle. $body', 'تذكير: $cleanTitle. $body');
    final nativeStatus = await scheduleVoiceAlarm(
      id: id,
      at: localTarget,
      title: title,
      body: body,
      spoken: spoken,
      daily: true,
    );
    if (nativeStatus == 1) {
      // An older install may still have the plain scheduled notification: drop it so the
      // reminder is not shown twice.
      try {
        await _plugin?.cancel(id);
      } on MissingPluginException {
        // Ignore in tests.
      } on PlatformException {
        // Ignore.
      }
      return;
    }
    final scheduled = tz.TZDateTime.from(localTarget, tz.UTC);
    try {
      await _plugin?.zonedSchedule(
        id,
        title,
        body,
        scheduled,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'personaa_reminders',
            'Personaa Reminders',
            importance: Importance.high,
            priority: Priority.high,
          ),
          iOS: DarwinNotificationDetails(),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: DateTimeComponents.time,
      );
    } on MissingPluginException {
      // Ignore in tests.
    } on PlatformException {
      // Ignore if exact alarms restricted.
    }
  }

  Future<void> cancel(int id) async {
    if (_canUseNative) {
      try {
        await _native.invokeMethod('cancelVoiceAlarm', {'id': id});
      } on MissingPluginException {
        // Ignore in tests.
      } on PlatformException {
        // Ignore.
      }
    }
    await init();
    if (!_initialized) return;
    try {
      await _plugin?.cancel(id);
    } on MissingPluginException {
      // Ignore in tests.
    } on PlatformException {
      // Ignore if the notification no longer exists.
    }
  }

  Future<void> showInstant({
    required int id,
    required String title,
    required String body,
  }) async {
    await init();
    if (!_initialized) return;
    try {
      await _plugin?.show(
        id,
        title,
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'personaa_alerts',
            'Personaa Alerts',
            importance: Importance.high,
            priority: Priority.high,
          ),
          iOS: DarwinNotificationDetails(),
        ),
      );
    } on MissingPluginException {
      // Ignore in tests.
    } on PlatformException {
      // Ignore if notifications are blocked.
    }
  }
}
