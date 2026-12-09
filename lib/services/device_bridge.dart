import 'package:device_calendar/device_calendar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart' hide Event;
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

class DeviceBridge {
  final DeviceCalendarPlugin _calendarPlugin = DeviceCalendarPlugin();

  Future<Map<String, bool>> getPermissionStatuses() async {
    try {
      final contacts = await Permission.contacts.status;
      final calendar = await Permission.calendarFullAccess.status;
      final phone = await Permission.phone.status;
      final location = await Permission.locationWhenInUse.status;
      final notif = await Permission.notification.status;
      final btConnect = await Permission.bluetoothConnect.status;
      final btScan = await Permission.bluetoothScan.status;
      return {
        'Contacts': contacts.isGranted || contacts.isLimited,
        'Calendar': calendar.isGranted || calendar.isLimited,
        'Phone': phone.isGranted || phone.isLimited,
        'Location': location.isGranted || location.isLimited,
        'Notifications': notif.isGranted || notif.isLimited,
        'Nearby': (btConnect.isGranted || btConnect.isLimited) &&
            (btScan.isGranted || btScan.isLimited),
      };
    } on MissingPluginException {
      return {
        'Contacts': false,
        'Calendar': false,
        'Phone': false,
        'Location': false,
        'Notifications': false,
        'Nearby': false,
      };
    }
  }

  Future<Map<String, bool>> requestMissingPermissions() async {
    try {
      final current = await getPermissionStatuses();
      final toRequest = <Permission>[
        if (current['Contacts'] != true) Permission.contacts,
        if (current['Calendar'] != true) Permission.calendarFullAccess,
        if (current['Phone'] != true) Permission.phone,
        if (current['Location'] != true) Permission.locationWhenInUse,
        if (current['Notifications'] != true) Permission.notification,
        if (current['Nearby'] != true) ...[
          Permission.bluetoothScan,
          Permission.bluetoothConnect,
          Permission.nearbyWifiDevices,
        ],
      ];
      if (toRequest.isNotEmpty) {
        await toRequest.request();
      }
      return await getPermissionStatuses();
    } on MissingPluginException {
      return {
        'Contacts': false,
        'Calendar': false,
        'Phone': false,
        'Location': false,
        'Notifications': false,
        'Nearby': false,
      };
    }
  }

  Future<({double lat, double lon})?> getCurrentCoordinates() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return null;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 6),
        ),
      );
      return (lat: pos.latitude, lon: pos.longitude);
    } catch (_) {
      return null;
    }
  }

  Future<bool> requestCorePermissions() async {
    final res = await requestMissingPermissions();
    return res.values.every((v) => v);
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
