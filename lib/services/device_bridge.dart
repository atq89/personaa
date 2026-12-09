import 'package:device_calendar/device_calendar.dart';
import 'package:flutter_contacts/flutter_contacts.dart' hide Event;
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

class DeviceBridge {
  final DeviceCalendarPlugin _calendarPlugin = DeviceCalendarPlugin();

  Future<bool> requestCorePermissions() async {
    final statuses = await [
      Permission.contacts,
      Permission.calendarFullAccess,
      Permission.phone,
    ].request();
    return statuses.values.every((s) => s.isGranted || s.isLimited);
  }

  Future<List<Contact>> loadContacts() async {
    if (!await FlutterContacts.requestPermission(readonly: true)) {
      return [];
    }
    return FlutterContacts.getContacts(withProperties: true);
  }

  Future<List<Event>> loadTodayCalendarEvents() async {
    final perm = await _calendarPlugin.requestPermissions();
    if (!(perm.data ?? false)) return [];
    final cals = await _calendarPlugin.retrieveCalendars();
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    final end = start.add(const Duration(days: 1));
    final all = <Event>[];
    for (final cal in cals.data ?? <Calendar>[]) {
      if (cal.id == null) continue;
      final res = await _calendarPlugin.retrieveEvents(
        cal.id!,
        RetrieveEventsParams(startDate: start, endDate: end),
      );
      if (res.data != null) all.addAll(res.data!);
    }
    return all;
  }

  Future<void> launchEmailOrSms({
    required String channel,
    required String address,
    required String subject,
    required String body,
  }) async {
    final uri = channel == 'email'
        ? Uri(
            scheme: 'mailto',
            path: address,
            queryParameters: {'subject': subject, 'body': body},
          )
        : Uri(
            scheme: 'sms',
            path: address,
            queryParameters: {'body': body},
          );
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }
}
