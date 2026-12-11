import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

class NotificationService {
  FlutterLocalNotificationsPlugin? _plugin;
  bool _initialized = false;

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
