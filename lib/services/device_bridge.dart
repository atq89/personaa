import 'dart:convert';
import 'dart:io';
import 'package:device_calendar/device_calendar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart' hide Event;
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'package:url_launcher/url_launcher.dart';
import 'app_i18n.dart';

class DeviceBridge {
  final DeviceCalendarPlugin _calendarPlugin = DeviceCalendarPlugin();
  static const MethodChannel _nativeChannel =
      MethodChannel('personal_assistant/notifications');
  static const String _prefPushedEventIds = 'pa_pushed_device_event_ids';

  /// True when the last launchEmailOrSms failed only because no phone number
  /// could be found (lets callers prompt for one, independent of UI language).
  bool lastMissingNumber = false;

  List<Contact>? _contactsCache;
  DateTime? _contactsLoadedAt;

  /// Android 10+: whether Personaa holds the Call Screening role (needed for
  /// the caller capture in AssistantCallScreeningService to run at all).
  Future<bool> isCallScreeningEnabled() async {
    try {
      return await _nativeChannel.invokeMethod<bool>('isCallScreeningRoleHeld') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestCallScreeningRole() async {
    try {
      return await _nativeChannel.invokeMethod<bool>('requestCallScreeningRole') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Missed-call auto-reply: enabled flag, message and what is still missing
  /// (accessibility service, call-log and SMS permissions, WhatsApp).
  Future<Map<String, dynamic>> getAutoReplyConfig() async {
    try {
      final raw = await _nativeChannel.invokeMethod<Map<dynamic, dynamic>>('getAutoReplyConfig');
      return {for (final e in (raw ?? const {}).entries) e.key.toString(): e.value};
    } catch (_) {
      return {};
    }
  }

  Future<void> setAutoReplyConfig({required bool enabled, required String message}) async {
    try {
      await _nativeChannel.invokeMethod('setAutoReplyConfig', {'enabled': enabled, 'message': message});
    } catch (_) {}
  }

  Future<bool> openAccessibilitySettings() async {
    try {
      return await _nativeChannel.invokeMethod<bool>('openAccessibilitySettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Call log (to see missed calls) and SMS (fallback for callers without WhatsApp).
  Future<void> requestAutoReplyPermissions() async {
    try {
      await Permission.phone.request();
      await Permission.sms.request();
    } catch (_) {}
  }

  /// Opens the phone's QR scanner (Google Play services). Returns the scanned
  /// text, '' when cancelled; throws with a readable message on failure.
  Future<String> scanQrCode() async {
    try {
      return (await _nativeChannel.invokeMethod<String>('scanQrCode') ?? '').trim();
    } on PlatformException catch (e) {
      throw Exception(AppI18n.t(
        'QR scanner not available (${e.message ?? e.code}). If it was just installed, try again in a minute.',
        'ماسح QR غير متاح (${e.message ?? e.code}). إذا تم تثبيته للتو فحاول بعد دقيقة.',
      ));
    } on MissingPluginException {
      throw Exception(AppI18n.t('QR scanning works on Android only.', 'مسح QR يعمل على أندرويد فقط.'));
    }
  }

  /// Device-calendar event IDs that Personaa itself created (so the next pull
  /// does not import them back as duplicates).
  Future<Set<String>> pushedDeviceEventIds() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_prefPushedEventIds) ?? const <String>[]).toSet();
  }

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

  Future<List<Contact>> loadContacts({bool forceRefresh = false}) async {
    final fresh = _contactsLoadedAt != null &&
        DateTime.now().difference(_contactsLoadedAt!) < const Duration(minutes: 5);
    if (!forceRefresh && fresh && _contactsCache != null) return _contactsCache!;
    if (!await FlutterContacts.requestPermission(readonly: true)) {
      return [];
    }
    _contactsCache = await FlutterContacts.getContacts(withProperties: true);
    _contactsLoadedAt = DateTime.now();
    return _contactsCache!;
  }

  /// Contact display name for a phone number (last 9 digits match), or null.
  Future<String?> contactNameForNumber(String raw) async {
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 7) return null;
    final tail = digits.length > 9 ? digits.substring(digits.length - 9) : digits;
    try {
      for (final c in await loadContacts()) {
        for (final p in c.phones) {
          final d = p.number.replaceAll(RegExp(r'\D'), '');
          if (d.length >= 7 && d.endsWith(tail)) return c.displayName;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Picks the contact for a sender name safely: exact name first, then all
  /// name words matching; a loose "contains" match is accepted only when it is
  /// unique, so "Ali" never silently resolves to "Khalid Ali" or "Alia".
  Contact? _matchContact(List<Contact> contacts, Iterable<String> rawQueries,
      bool Function(Contact) usable) {
    final queries = rawQueries
        .map((q) => q.replaceFirst(RegExp(r'^~'), '').replaceAll(RegExp(r'<[^>]*>'), '').trim().toLowerCase())
        .where((q) => q.length >= 2 && !RegExp(r'^\+?[\d\s\-()]+$').hasMatch(q))
        .toSet();
    if (queries.isEmpty) return null;
    final pool = contacts.where(usable).toList();
    for (final q in queries) {
      for (final c in pool) {
        if (c.displayName.trim().toLowerCase() == q) return c;
      }
    }
    for (final q in queries) {
      final words = q.split(RegExp(r'\s+')).where((w) => w.length >= 2).toList();
      if (words.length < 2) continue;
      final hits = pool.where((c) {
        final name = c.displayName.toLowerCase();
        return words.every((w) => RegExp('(^|\\s)${RegExp.escape(w)}(\\s|\$)').hasMatch(name));
      }).toList();
      if (hits.length == 1) return hits.first;
    }
    for (final q in queries) {
      if (q.length < 3) continue;
      final hits = pool.where((c) {
        final name = c.displayName.trim().toLowerCase();
        return name.isNotEmpty && (name.contains(q) || (name.length >= 3 && q.contains(name)));
      }).toList();
      if (hits.length == 1) return hits.first;
    }
    return null;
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
      final ok = res?.isSuccess == true;
      final newId = res?.data;
      if (ok && newId != null && newId.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        final ids = (prefs.getStringList(_prefPushedEventIds) ?? <String>[]).toList()..add(newId);
        if (ids.length > 500) ids.removeRange(0, ids.length - 500);
        await prefs.setStringList(_prefPushedEventIds, ids);
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openInstalledApp(String appName) async {
    try {
      return await _nativeChannel.invokeMethod<bool>('openApp', {'name': appName}) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> listenVoiceCommand({String prompt = 'Speak to Personaa...'}) async {
    const ch = MethodChannel('personal_assistant/speech');
    try {
      final prefs = await SharedPreferences.getInstance();
      final lang = (prefs.getString('speech_lang') ?? '').trim();
      if ((prefs.getString('voice_engine') ?? 'phone') == 'pc') {
        final viaPc = await _listenViaPc(prefs, ch, lang);
        if (viaPc != null) return viaPc; // null = the PC could not be used, so fall back to the phone's own dialog
      }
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

  /// Records one command on the phone and lets the PC's Whisper turn it into text (Arabic + English).
  /// Returns the text ('' when nobody spoke) or null when the PC route is not available.
  Future<String?> _listenViaPc(SharedPreferences prefs, MethodChannel ch, String lang) async {
    final base = (prefs.getString('backend_url') ?? '').trim().replaceAll(RegExp(r'/+$'), '');
    final token = (prefs.getString('api_token') ?? '').trim();
    if (base.isEmpty || token.isEmpty) return null;
    if (!await Permission.microphone.request().isGranted) return null;
    String path = '';
    try {
      path = await ch.invokeMethod<String>('recordWav', {'maxSeconds': 25, 'silenceMs': 1600}) ?? '';
      if (path == '!error') return null;
      if (path.isEmpty) return '';
      final bytes = await File(path).readAsBytes();
      final code = lang.startsWith('ar') ? 'ar' : (lang.startsWith('en') ? 'en' : '');
      final res = await http
          .post(
            Uri.parse('$base/voice/transcribe').replace(queryParameters: {if (code.isNotEmpty) 'lang': code}),
            headers: {'X-PA-Token': token, 'Content-Type': 'audio/wav'},
            body: bytes,
          )
          .timeout(const Duration(seconds: 45));
      if (res.statusCode != 200) return null;
      final text = (jsonDecode(utf8.decode(res.bodyBytes))['text'] ?? '').toString().trim();
      return text;
    } catch (_) {
      return null;
    } finally {
      if (path.isNotEmpty && path != '!error') {
        try {
          await File(path).delete();
        } catch (_) {}
      }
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
      final c = _matchContact(contacts, [senderName, address], (c) => c.phones.isNotEmpty);
      if (c != null) {
        for (final p in c.phones) {
          final normalized = _normalizeDigits(
            p.number,
            defaultCountryCode: defaultCountryCode,
          );
          if (normalized.isNotEmpty) return normalized;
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
      final c = _matchContact(contacts, [senderName, address], (c) => c.emails.isNotEmpty);
      if (c != null) return c.emails.first.address;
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
    lastMissingNumber = false;
    final ch = channel.toLowerCase();
    final who = senderName.isEmpty ? address : senderName;
    // Build query strings by hand: Uri(queryParameters:) encodes spaces as "+",
    // which mail and SMS apps show literally ("Hello+Ahmed").
    String q(Map<String, String> params) => params.entries
        .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
        .join('&');
    if (ch == 'email') {
      final email = await _resolveEmail(address, senderName) ?? '';
      if (email.isEmpty) {
        return AppI18n.t('No email address found for $who.', 'لم يتم العثور على بريد إلكتروني لـ $who.');
      }
      final uri = Uri.parse('mailto:$email?${q({'subject': subject, 'body': body})}');
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return null;
      return AppI18n.t('Could not open the email app.', 'تعذر فتح تطبيق البريد.');
    }

    final digits = await _resolvePhoneDigits(
      address,
      senderName,
      defaultCountryCode: defaultCountryCode,
    );
    if (digits == null || digits.isEmpty) {
      lastMissingNumber = true;
      return AppI18n.t(
        'No phone number found for "$who". Save it in Contacts or enter it now.',
        'لا يوجد رقم هاتف لـ "$who". احفظه في جهات الاتصال أو أدخله الآن.',
      );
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
      return AppI18n.t('Could not open WhatsApp for $digits.', 'تعذر فتح واتساب للرقم $digits.');
    }

    try {
      if (await Permission.sms.isGranted) {
        final sent = await _nativeChannel.invokeMethod<bool>('sendSms', {
          'phone': '+$digits',
          'body': body,
        });
        if (sent == true) return null;
      }
    } catch (_) {}

    final smsUri = Uri.parse('sms:+$digits?${q({'body': body})}');
    if (await launchUrl(smsUri, mode: LaunchMode.externalApplication)) return null;
    return AppI18n.t('Could not open the messaging app.', 'تعذر فتح تطبيق الرسائل.');
  }
}
