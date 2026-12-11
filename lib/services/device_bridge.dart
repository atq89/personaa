import 'dart:convert';
import 'package:device_calendar/device_calendar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart' hide Event;
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'package:url_launcher/url_launcher.dart';

class DeviceBridge {
  final DeviceCalendarPlugin _calendarPlugin = DeviceCalendarPlugin();

  Future<Map<String, bool>> getPermissionStatuses() async {
    try {
      final contacts = await Permission.contacts.status;
      final calendar = await Permission.calendarFullAccess.status;
      final phone = await Permission.phone.status;
      final sms = await Permission.sms.status;
      final location = await Permission.locationWhenInUse.status;
      final notif = await Permission.notification.status;
      final btConnect = await Permission.bluetoothConnect.status;
      final btScan = await Permission.bluetoothScan.status;
      return {
        'Contacts': contacts.isGranted || contacts.isLimited,
        'Calendar': calendar.isGranted || calendar.isLimited,
        'Phone': phone.isGranted || phone.isLimited,
        'SMS': sms.isGranted,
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
        'SMS': false,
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
        'SMS': false,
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
    final end = start.add(const Duration(days: 7));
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

  Future<bool> addEventToDeviceCalendar({
    required String title,
    required DateTime start,
    required DateTime end,
    String description = '',
  }) async {
    try {
      try {
        tz.local;
      } catch (_) {
        tz_data.initializeTimeZones();
      }
      final perm = await _calendarPlugin.requestPermissions();
      if (!(perm.data ?? false)) return false;
      final cals = await _calendarPlugin.retrieveCalendars();
      final writable = (cals.data ?? <Calendar>[])
          .where((c) => c.id != null && c.isReadOnly != true)
          .toList();
      if (writable.isEmpty) return false;
      final cal = writable.firstWhere(
        (c) => c.isDefault == true,
        orElse: () => writable.first,
      );
      final ev = Event(
        cal.id,
        title: title,
        description: description,
        start: tz.TZDateTime.from(start, tz.local),
        end: tz.TZDateTime.from(end, tz.local),
      );
      final res = await _calendarPlugin.createOrUpdateEvent(ev);
      return res?.isSuccess == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openInstalledApp(String appName) async {
    const ch = MethodChannel('personal_assistant/notifications');
    try {
      return await ch.invokeMethod<bool>('openApp', {'name': appName}) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> listenVoiceCommand({String prompt = 'Speak to Personaa...'}) async {
    const ch = MethodChannel('personal_assistant/speech');
    try {
      final prefs = await SharedPreferences.getInstance();
      final lang = (prefs.getString('speech_lang') ?? '').trim();
      return (await ch.invokeMethod<String>('listenOnce', {
                'prompt': prompt,
                if (lang.isNotEmpty) 'language': lang,
              }) ??
              '')
          .trim();
    } catch (_) {
      return '';
    }
  }

  static const String _prefNumberCache = 'pa_unsaved_number_cache';

  String _normalizeDigits(String raw, {String defaultCountryCode = '966'}) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\u200E\u200F\u202A-\u202E\u2066-\u2069]'), '')
        .trim();
    var digits = cleaned.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 9 || digits.length > 15) return '';
    if (cleaned.startsWith('+')) return digits;
    if (digits.startsWith('00')) {
      final stripped = digits.substring(2);
      return (stripped.length >= 9 && stripped.length <= 15) ? stripped : '';
    }
    if (digits.startsWith('0') && defaultCountryCode.isNotEmpty) {
      return '$defaultCountryCode${digits.substring(1)}';
    }
    if (digits.length == 9 &&
        digits.startsWith('5') &&
        defaultCountryCode == '966') {
      return '966$digits';
    }
    return digits;
  }

  Future<void> rememberPhoneNumber(String senderName, String rawPhone) async {
    final norm = _normalizeDigits(rawPhone);
    final key = senderName.replaceFirst(RegExp(r'^~'), '').trim().toLowerCase();
    if (norm.isEmpty || key.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefNumberCache);
    final map = raw != null && raw.isNotEmpty
        ? Map<String, String>.from(jsonDecode(raw) as Map)
        : <String, String>{};
    map[key] = norm;
    await prefs.setString(_prefNumberCache, jsonEncode(map));
  }

  Future<String?> _getRememberedPhone(String senderName, String address) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefNumberCache);
      if (raw == null || raw.isEmpty) return null;
      final map = Map<String, String>.from(jsonDecode(raw) as Map);
      for (final candidate in [senderName, address]) {
        final k = candidate.replaceFirst(RegExp(r'^~'), '').trim().toLowerCase();
        if (k.isNotEmpty && map[k] != null && map[k]!.isNotEmpty) {
          return _normalizeDigits(map[k]!);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _resolvePhoneDigits(
    String address,
    String senderName, {
    String defaultCountryCode = '966',
  }) async {
    final phoneRx = RegExp(r'(?:\+|00|0)\d[\d\s\-()]{7,15}\d|\b5\d{8}\b');
    for (final src in [address, senderName]) {
      if (src.contains('@')) continue;
      final cleanSrc = src
          .replaceAll(RegExp(r'[\u200E\u200F\u202A-\u202E\u2066-\u2069]'), '')
          .trim();
      final m = phoneRx.firstMatch(cleanSrc);
      if (m != null) {
        final direct = _normalizeDigits(
          m.group(0)!,
          defaultCountryCode: defaultCountryCode,
        );
        if (direct.isNotEmpty) return direct;
      }
    }

    try {
      final contacts = await loadContacts();
      final queries = <String>{
        senderName.replaceFirst(RegExp(r'^~'), '').trim().toLowerCase(),
        address.replaceFirst(RegExp(r'^~'), '').trim().toLowerCase(),
      }..removeWhere((q) => q.isEmpty || RegExp(r'^\+?\d+$').hasMatch(q));
      for (final c in contacts) {
        final name = c.displayName.trim().toLowerCase();
        if (name.isEmpty) continue;
        final matched = queries.any(
          (q) => name == q || name.contains(q) || q.contains(name),
        );
        if (matched && c.phones.isNotEmpty) {
          for (final p in c.phones) {
            final normalized = _normalizeDigits(
              p.number,
              defaultCountryCode: defaultCountryCode,
            );
            if (normalized.isNotEmpty) return normalized;
          }
        }
      }
    } catch (_) {}

    final cached = await _getRememberedPhone(senderName, address);
    if (cached != null && cached.isNotEmpty) return cached;
    return null;
  }

  Future<String?> _resolveEmail(String address, String senderName) async {
    final emailMatch = RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+').firstMatch(address);
    if (emailMatch != null) return emailMatch.group(0);
    try {
      final contacts = await loadContacts();
      final q = senderName.trim().toLowerCase();
      for (final c in contacts) {
        final name = c.displayName.trim().toLowerCase();
        if (q.isNotEmpty &&
            (name == q || name.contains(q) || q.contains(name)) &&
            c.emails.isNotEmpty) {
          return c.emails.first.address;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<String?> launchEmailOrSms({
    required String channel,
    required String address,
    required String subject,
    required String body,
    String senderName = '',
    String defaultCountryCode = '966',
  }) async {
    final ch = channel.toLowerCase();
    if (ch == 'email') {
      final email = await _resolveEmail(address, senderName) ?? '';
      if (email.isEmpty) {
        return 'No email address found for ${senderName.isEmpty ? address : senderName}.';
      }
      final uri = Uri(
        scheme: 'mailto',
        path: email,
        queryParameters: {'subject': subject, 'body': body},
      );
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return null;
      return 'Could not open email app.';
    }

    final digits = await _resolvePhoneDigits(
      address,
      senderName,
      defaultCountryCode: defaultCountryCode,
    );
    if (digits == null || digits.isEmpty) {
      return 'No phone number found in Contacts for "${senderName.isEmpty ? address : senderName}". Save their phone number in Contacts to send via $channel.';
    }

    if (ch == 'whatsapp') {
      final waUri = Uri.parse(
        'https://wa.me/$digits?text=${Uri.encodeComponent(body)}',
      );
      if (await canLaunchUrl(waUri) &&
          await launchUrl(waUri, mode: LaunchMode.externalApplication)) {
        return null;
      }
      final nativeWa = Uri.parse(
        'whatsapp://send?phone=$digits&text=${Uri.encodeComponent(body)}',
      );
      if (await launchUrl(nativeWa, mode: LaunchMode.externalApplication)) {
        return null;
      }
      return 'Could not open WhatsApp for $digits.';
    }

    try {
      if (await Permission.sms.isGranted) {
        const ch = MethodChannel('personal_assistant/notifications');
        final sent = await ch.invokeMethod<bool>('sendSms', {
          'phone': '+$digits',
          'body': body,
        });
        if (sent == true) return null;
      }
    } catch (_) {}

    final smsUri = Uri(
      scheme: 'sms',
      path: digits,
      queryParameters: {'body': body},
    );
    if (await launchUrl(smsUri, mode: LaunchMode.externalApplication)) return null;
    return 'Could not open messaging app.';
  }
}
