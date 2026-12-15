import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/assistant_models.dart';
import 'api_client.dart';
import 'app_i18n.dart';
import 'background_bridge.dart';
import 'call_recording_sync.dart';
import 'dialogue_bridge.dart';
import 'device_bridge.dart';
import 'voice_service.dart';
import 'wake_word_bridge.dart';

class AutoSyncService with WidgetsBindingObserver {
  static const MethodChannel _notifChannel =
      MethodChannel('personal_assistant/notifications');
  static const String _prefPendingQueue = 'pa_pending_ingest_queue';
  static const String _prefAnnouncedCritical = 'pa_announced_critical_ids';
  static const String _prefQuietHours = 'voice_quiet_hours';
  static const String _prefSyncedToDevice = 'synced_to_device_cal_ids';
  static const String _prefAnnouncedJob = 'pa_announced_doc_job';

  final ApiClient api;
  final DeviceBridge device;
  final void Function(AssistantMessage latest, int count)? onCriticalAlert;

  final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: const [
      'https://www.googleapis.com/auth/gmail.readonly',
      'https://www.googleapis.com/auth/gmail.send',
    ],
  );

  Timer? _timer;
  Timer? _alertTimer;
  bool _syncing = false;
  bool _checkingAlerts = false;
  DateTime? lastSyncedAt;
  final ValueNotifier<String> statusText = ValueNotifier<String>('');

  /// Bumped after every completed sync so open screens can refresh themselves.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Set<String> _announcedApptAlerts = <String>{};
  final Set<int> _announcedCriticalIds = <int>{};
  final Set<String> _announcedRemindersToday = <String>{};
  bool _criticalIdsLoaded = false;

  AutoSyncService({
    required this.api,
    required this.device,
    this.onCriticalAlert,
  });

  void start() {
    WidgetsBinding.instance.addObserver(this);
    _beat();
    syncNow();
    _timer?.cancel();
    _alertTimer?.cancel();
    // On mobile data (a metered network) the checks run less often to save data; Wi-Fi keeps the full pace.
    _timer = Timer.periodic(const Duration(minutes: 5), (_) async {
      if (await _isMetered() && ++_meteredSyncTicks % 3 != 0) return;
      syncNow();
    });
    _alertTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) async {
        _beat();
        if (await _isMetered() && ++_meteredAlertTicks % 5 != 0) return;
        checkProactiveAlerts();
      },
    );
  }

  int _meteredSyncTicks = 0;
  int _meteredAlertTicks = 0;
  bool _meteredCache = false;
  DateTime? _meteredAt;
  static const MethodChannel _netCh = MethodChannel('personal_assistant/notifications');

  /// True on mobile data or any network Android marks as metered.
  Future<bool> _isMetered() async {
    final at = _meteredAt;
    if (at != null && DateTime.now().difference(at) < const Duration(seconds: 30)) return _meteredCache;
    try {
      _meteredCache = (await _netCh.invokeMethod<bool>('netMetered')) ?? false;
    } catch (_) {
      _meteredCache = false;
    }
    _meteredAt = DateTime.now();
    return _meteredCache;
  }

  /// Tells the background service the open app is alive and doing the work (so it waits).
  Future<void> _beat({bool clear = false}) async {
    if (BgOptions.background) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(BgOptions.prefHeartbeat, clear ? 0 : DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  /// True on mobile data (used by the background runner to sync less often).
  Future<bool> meteredNow() => _isMetered();

  void stop() {
    _beat(clear: true);
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _alertTimer?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      syncNow();
    }
  }

  static Future<bool> isQuietHoursEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefQuietHours) ?? true;
  }

  static Future<void> setQuietHoursEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefQuietHours, enabled);
  }

  /// True during sleep hours or while an appointment is running (when quiet
  /// hours are on). Notifications still appear; only spoken alerts pause.
  Future<bool> isQuietNow({List<AppointmentEntry>? appts}) async {
    if (!await isQuietHoursEnabled()) return false;
    final now = DateTime.now();
    try {
      final p = await api.local.fetchProfile();
      if (api.local.isInSleepHours(now, p.sleepStart, p.sleepEnd)) return true;
    } catch (_) {}
    try {
      final list = appts ?? await api.fetchAppointments();
      for (final a in list) {
        final s = DateTime.tryParse(a.startIso);
        final e = DateTime.tryParse(a.endIso);
        if (s != null && e != null && !now.isBefore(s) && now.isBefore(e)) return true;
      }
    } catch (_) {}
    return false;
  }

  DateTime? _voiceConfigAt;
  final Set<String> _armedNative = <String>{};

  /// Keeps the native (screen-locked) voice alarms in step with the voice and quiet-hours settings.
  Future<void> _syncNativeVoice() async {
    final last = _voiceConfigAt;
    if (last != null && DateTime.now().difference(last) < const Duration(minutes: 10)) return;
    _voiceConfigAt = DateTime.now();
    try {
      final p = await api.local.fetchProfile();
      await api.local.notifications.setVoiceConfig(
        voice: await VoiceService.isEnabled(),
        quiet: await isQuietHoursEnabled(),
        sleepStart: p.sleepStart,
        sleepEnd: p.sleepEnd,
      );
    } catch (_) {}
  }

  /// Arms the "in 15 minutes" and "in 5 minutes" spoken alerts as native alarms, once per appointment.
  Future<void> _armNativeAppointmentAlerts(AppointmentEntry a, DateTime start, DateTime now) async {
    if (start.difference(now) > const Duration(hours: 36) || !start.isAfter(now)) return;
    final withWho = a.withPerson.isNotEmpty ? AppI18n.t(' with ${a.withPerson}', ' مع ${a.withPerson}') : '';
    final notif = api.local.notifications;
    try {
      final k15 = '${a.id}:${a.startIso}:15';
      if (!_armedNative.contains(k15)) {
        final msg = AppI18n.t(
          'Reminder: you have ${a.title}$withWho in 15 minutes.',
          'تذكير: لديك ${a.title}$withWho بعد 15 دقيقة.',
        );
        final r = await notif.scheduleVoiceAlarm(
          id: 7000 + a.id,
          at: start.subtract(const Duration(minutes: 15)),
          title: AppI18n.t('In 15 min: ${a.title}', 'بعد 15 دقيقة: ${a.title}'),
          body: msg,
          spoken: msg,
        );
        if (r != 0) _armedNative.add(k15);
      }
      final k5 = '${a.id}:${a.startIso}:5';
      if (!_armedNative.contains(k5)) {
        final msg = AppI18n.t(
          'Heads up! You have ${a.title}$withWho in 5 minutes.',
          'تنبيه! لديك ${a.title}$withWho بعد 5 دقائق.',
        );
        final r = await notif.scheduleVoiceAlarm(
          id: 7500 + a.id,
          at: start.subtract(const Duration(minutes: 5)),
          title: AppI18n.t('Starting in 5 min: ${a.title}', 'يبدأ بعد 5 د: ${a.title}'),
          body: msg,
          spoken: msg,
        );
        if (r != 0) _armedNative.add(k5);
      }
    } catch (_) {}
  }

  Future<void> _speakAlert(String text, {bool quiet = false}) async {
    if (quiet || BgOptions.background) return; // the closed app only notifies; native alarms do the spoken reminders
    await VoiceService.speak(text, vault: api.local.vault);
  }

  Future<String?> connectGmail() async {
    try {
      final account = await _googleSignIn.signIn();
      if (account == null) {
        return AppI18n.t('Google sign-in was cancelled.', 'تم إلغاء تسجيل الدخول إلى Google.');
      }
      await syncNow();
      return null;
    } catch (e) {
      return AppI18n.t(
        'Google Sign-In failed ($e). Check the OAuth SHA-1 or use IMAP with an App Password.',
        'فشل تسجيل الدخول إلى Google ($e). تحقق من SHA-1 أو استخدم IMAP بكلمة مرور التطبيقات.',
      );
    }
  }

  Future<String?> getGmailAccessToken() async {
    try {
      final account = await _googleSignIn.signInSilently();
      if (account == null) return null;
      final auth = await account.authentication;
      return auth.accessToken;
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadAnnouncedCritical() async {
    if (_criticalIdsLoaded) return;
    _criticalIdsLoaded = true;
    final prefs = await SharedPreferences.getInstance();
    for (final s in prefs.getStringList(_prefAnnouncedCritical) ?? const <String>[]) {
      final id = int.tryParse(s);
      if (id != null) _announcedCriticalIds.add(id);
    }
  }

  Future<void> _saveAnnouncedCritical() async {
    final prefs = await SharedPreferences.getInstance();
    final ids = _announcedCriticalIds.toList();
    final keep = ids.length > 300 ? ids.sublist(ids.length - 300) : ids;
    await prefs.setStringList(
      _prefAnnouncedCritical,
      keep.map((e) => '$e').toList(),
    );
  }

  Future<void> checkProactiveAlerts() async {
    if (_checkingAlerts) return;
    _checkingAlerts = true;
    try {
      await _checkProactiveAlerts();
    } finally {
      _checkingAlerts = false;
    }
  }

  Future<void> _checkProactiveAlerts() async {
    final now = DateTime.now();
    List<AppointmentEntry> appts = const [];
    try {
      appts = await api.fetchAppointments();
    } catch (_) {}
    final quiet = await isQuietNow(appts: appts);
    await _syncNativeVoice();
    try {
      await WakeWordBridge.sync(api);
      await DialogueBridge.push(api);
    } catch (_) {}

    // 1. Spoken + notification reminders 15 min & 5 min before appointments
    for (final a in (BgOptions.allow(BgOptions.appts) ? appts : const <AppointmentEntry>[])) {
      final start = DateTime.tryParse(a.startIso);
      if (start == null) continue;
      final mins = start.difference(now).inMinutes;
      await _armNativeAppointmentAlerts(a, start, now);
      final withWho = a.withPerson.isNotEmpty
          ? AppI18n.t(' with ${a.withPerson}', ' مع ${a.withPerson}')
          : '';
      try {
        if (mins >= 12 && mins <= 16) {
          if (_announcedApptAlerts.add('${a.id}:15') && !await api.local.notifications.nativeHandles(7000 + a.id)) {
            final msg = AppI18n.t(
              'Reminder: you have ${a.title}$withWho in 15 minutes.',
              'تذكير: لديك ${a.title}$withWho بعد 15 دقيقة.',
            );
            await api.local.notifications.showInstant(
              id: 7000 + a.id,
              title: AppI18n.t('In 15 min: ${a.title}', 'بعد 15 دقيقة: ${a.title}'),
              body: msg,
            );
            await _speakAlert(msg, quiet: quiet);
          }
        } else if (mins >= 1 && mins <= 6) {
          if (_announcedApptAlerts.add('${a.id}:5') && !await api.local.notifications.nativeHandles(7500 + a.id)) {
            final msg = AppI18n.t(
              'Heads up! You have ${a.title}$withWho in $mins minutes.',
              'تنبيه! لديك ${a.title}$withWho بعد $mins دقائق.',
            );
            await api.local.notifications.showInstant(
              id: 7500 + a.id,
              title: AppI18n.t('Starting in $mins min: ${a.title}', 'يبدأ بعد $mins د: ${a.title}'),
              body: msg,
            );
            await _speakAlert(msg, quiet: quiet);
          }
        }
      } catch (_) {}
    }

    // 2. Spoken daily/exercise reminders (window of 2 minutes so a delayed
    //    timer tick never skips one). Same notification id as the scheduled
    //    reminder, so the user sees one notification, not two.
    if (BgOptions.allow(BgOptions.appts)) try {
      final todayPrefix =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final rems = await api.fetchReminders();
      for (final r in rems) {
        final hhmm = (r['time_hhmm'] ?? '').toString().trim();
        final parts = hhmm.split(':');
        if (parts.length != 2) continue;
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h == null || m == null) continue;
        final due = DateTime(now.year, now.month, now.day, h, m);
        final diff = now.difference(due).inSeconds;
        final id = (r['id'] is int) ? r['id'] as int : int.tryParse('${r['id']}') ?? 0;
        final key = '$todayPrefix:$id:$hhmm';
        if (diff >= 0 && diff < 120 && _announcedRemindersToday.add(key)) {
          // A native alarm already reads this one aloud (works with the screen locked).
          if (await api.local.notifications.nativeHandles(id)) continue;
          final title = (r['title'] ?? 'Reminder').toString();
          final lower = title.toLowerCase();
          final isExercise = lower.contains('exercise') ||
              lower.contains('workout') ||
              lower.contains('pushup') ||
              lower.contains('رياضة') ||
              lower.contains('تمرين');
          final spoken = isExercise
              ? AppI18n.t(
                  "It's time to exercise! Do 10 pushups, stretch, or start your workout now.",
                  'حان وقت الرياضة! قم بعشر تمارين ضغط أو تمدد أو ابدأ تمرينك الآن.',
                )
              : AppI18n.t('Reminder: $title', 'تذكير: $title');
          await api.local.notifications.showInstant(
            id: id,
            title: isExercise
                ? AppI18n.t('Exercise time!', 'وقت الرياضة!')
                : AppI18n.t('Personaa Reminder', 'تذكير من بيرسونا'),
            body: spoken,
          );
          await _speakAlert(spoken, quiet: quiet);
        }
      }
    } catch (_) {}

    // 3. Critical unread messages -> voice prompt & interactive confirmation flow
    if (BgOptions.allow(BgOptions.critical)) try {
      await _loadAnnouncedCritical();
      final msgs = await api.fetchMessages(limit: 60);
      final unannouncedCritical = msgs
          .where((m) =>
              m.priority == 'critical' &&
              m.status == 'unread' &&
              !_announcedCriticalIds.contains(m.id))
          .toList();
      if (unannouncedCritical.isNotEmpty) {
        for (final m in unannouncedCritical) {
          _announcedCriticalIds.add(m.id);
        }
        await _saveAnnouncedCritical();
        final latest = unannouncedCritical.first;
        await api.local.notifications.showInstant(
          id: 9000 + latest.id,
          title: AppI18n.t(
            'Critical message (${unannouncedCritical.length})',
            'رسالة حرجة (${unannouncedCritical.length})',
          ),
          body: '${latest.senderName}: ${latest.needsSummary}',
        );
        if (!quiet) onCriticalAlert?.call(latest, unannouncedCritical.length);
      }
    } catch (_) {}

    // 4. Adaptive goal coaching tip (critical=4h, serious=12h, etc.)
    if (BgOptions.allow(BgOptions.tips)) try {
      final updatedGoal = await api.refreshAdaptiveGoalTip();
      if (updatedGoal != null) {
        await api.local.notifications.showInstant(
          id: updatedGoal.id + 5000,
          title: AppI18n.t('Smart tip: ${updatedGoal.title}', 'نصيحة ذكية: ${updatedGoal.title}'),
          body: updatedGoal.lastTip,
        );
        await _speakAlert(
          AppI18n.t(
            'Goal tip for ${updatedGoal.title}: ${updatedGoal.lastTip}',
            'نصيحة لهدف ${updatedGoal.title}: ${updatedGoal.lastTip}',
          ),
          quiet: quiet,
        );
      }
    } catch (_) {}

    // 5. A document the PC finished building in the background (big decks and reports are built in stages)
    if (BgOptions.allow(BgOptions.docs) && !api.isStandalone) {
      try {
        final job = await api.documentJob();
        final j = job['job'];
        if (j is Map && (j['state'] == 'done' || j['state'] == 'error') && j['fetched'] != true) {
          final key = '${j['id']}:${j['state']}';
          final prefs = await SharedPreferences.getInstance();
          await prefs.reload();
          if (prefs.getString(_prefAnnouncedJob) != key) {
            await prefs.setString(_prefAnnouncedJob, key);
            final name = (j['file'] ?? j['name'] ?? '').toString();
            final ok = j['state'] == 'done';
            await api.local.notifications.showInstant(
              id: 9900,
              title: ok
                  ? AppI18n.t('Your document is ready', 'مستندك جاهز')
                  : AppI18n.t('Document could not be built', 'تعذّر إنشاء المستند'),
              body: ok
                  ? AppI18n.t('“$name” is ready. Open the Assistant tab and ask “is it ready?” to get it.',
                      '«$name» جاهز. افتح تبويب المساعد واسأل «هل هو جاهز؟» لاستلامه.')
                  : AppI18n.t('Open the Assistant tab and ask “is it ready?” to see why.',
                      'افتح تبويب المساعد واسأل «هل هو جاهز؟» لمعرفة السبب.'),
            );
          }
        }
      } catch (_) {}
    }
  }

  /// Pushes one app appointment into the phone calendar and remembers it, so
  /// the periodic sync does not push it a second time.
  Future<bool> pushAppointmentToDevice(AppointmentEntry a, {String description = ''}) async {
    final s = DateTime.tryParse(a.startIso);
    final e = DateTime.tryParse(a.endIso);
    if (s == null || e == null) return false;
    final ok = await device.addEventToDeviceCalendar(
      title: a.title,
      start: s,
      end: e,
      description: description.isNotEmpty
          ? description
          : (a.withPerson.isNotEmpty ? 'With ${a.withPerson}' : ''),
    );
    if (ok) {
      final prefs = await SharedPreferences.getInstance();
      final ids = (prefs.getStringList(_prefSyncedToDevice) ?? <String>[]).toSet()..add('${a.id}');
      await prefs.setStringList(_prefSyncedToDevice, ids.toList());
    }
    return ok;
  }

  Future<List<Map<String, dynamic>>> _readPendingQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefPendingQueue);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _writePendingQueue(List<Map<String, dynamic>> items) async {
    final prefs = await SharedPreferences.getInstance();
    final keep = items.length > 300 ? items.sublist(items.length - 300) : items;
    await prefs.setString(_prefPendingQueue, jsonEncode(keep));
  }

  Future<void> _syncCalendar() async {
    final appts = await api.fetchAppointments();
    final pushedIds = await device.pushedDeviceEventIds();
    // Skip device events that Personaa created itself, or that mirror an app
    // appointment (same title + start), so nothing is imported twice.
    final appKeys = appts
        .where((a) => a.source != 'device_calendar')
        .map((a) => '${a.title.trim().toLowerCase()}|${a.startIso.length >= 16 ? a.startIso.substring(0, 16) : a.startIso}')
        .toSet();
    final events = await device.loadTodayCalendarEvents();
    final payload = <Map<String, String>>[];
    for (final e in events) {
      if (e.eventId == null || e.start == null || e.end == null) continue;
      if (pushedIds.contains(e.eventId)) continue;
      // Via epoch millis: TZDateTime.toLocal() uses tz.local (UTC unless set),
      // while DateTime.fromMillisecondsSinceEpoch uses the phone's real zone.
      final startIso = DateTime.fromMillisecondsSinceEpoch(e.start!.millisecondsSinceEpoch)
          .toIso8601String()
          .substring(0, 16);
      final title = e.title ?? 'Calendar Event';
      if (appKeys.contains('${title.trim().toLowerCase()}|$startIso')) continue;
      payload.add({
        'external_id': e.eventId!,
        'title': title,
        'start_iso': startIso,
        'end_iso': DateTime.fromMillisecondsSinceEpoch(e.end!.millisecondsSinceEpoch)
            .toIso8601String()
            .substring(0, 16),
      });
    }
    await api.syncCalendarEvents(payload);

    // Two-way calendar sync: push AI-booked appointments back to Android Calendar
    final prefs = await SharedPreferences.getInstance();
    final syncedIds = (prefs.getStringList(_prefSyncedToDevice) ?? <String>[]).toSet();
    final now = DateTime.now();
    for (final a in appts) {
      if (a.source == 'device_calendar') continue;
      if (syncedIds.contains('${a.id}')) continue;
      final e = DateTime.tryParse(a.endIso);
      if (e == null || e.isBefore(now)) continue;
      await pushAppointmentToDevice(a);
    }
  }

  Future<void> _drainNotifications() async {
    final pending = await _readPendingQueue();
    try {
      final rawQueue =
          await _notifChannel.invokeMethod<String>('drainCapturedNotifications');
      if (rawQueue != null && rawQueue.isNotEmpty) {
        final items = jsonDecode(rawQueue) as List<dynamic>;
        for (final item in items) {
          pending.add(Map<String, dynamic>.from(item as Map));
        }
      }
    } on PlatformException {
      // Notification access not granted yet.
    } on MissingPluginException {
      // Non-Android platform.
    } catch (_) {}
    if (pending.isEmpty) return;
    // Persist first: if the app is killed or the server times out mid-way,
    // nothing captured from notifications is lost.
    await _writePendingQueue(pending);
    final remaining = List<Map<String, dynamic>>.from(pending);
    for (final m in pending) {
      try {
        await api.ingestMessage(
          channel: (m['channel'] ?? 'message').toString(),
          senderName: (m['sender_name'] ?? 'Unknown').toString(),
          senderAddress: (m['sender_address'] ?? 'Unknown').toString(),
          subject: '',
          body: (m['body'] ?? '').toString(),
          externalId: (m['external_id'] ?? '').toString(),
          isGroup: m['is_group'] == true,
        );
        remaining.remove(m);
        await _writePendingQueue(remaining);
      } catch (_) {
        break; // Server/AI unavailable: retry the rest on the next sync.
      }
    }
  }

  Future<void> _drainCalls() async {
    try {
      final rawCalls =
          await _notifChannel.invokeMethod<String>('drainCapturedCalls');
      if (rawCalls != null && rawCalls.isNotEmpty) {
        final calls = jsonDecode(rawCalls) as List<dynamic>;
        for (final item in calls) {
          final c = Map<String, dynamic>.from(item as Map);
          final num = (c['caller_number'] ?? '').toString().trim();
          final sid = (c['call_sid'] ?? '').toString().trim();
          if (num.isNotEmpty && sid.isNotEmpty) {
            await api.freeCallTurn(
              callSid: sid,
              callerNumber: num,
              speech: '',
            );
          }
        }
      }
    } on PlatformException {
      // Non-Android / call screening disabled.
    } on MissingPluginException {
      // Non-Android platform.
    } catch (_) {}
  }

  Future<void> syncNow() async {
    if (_syncing) return;
    _syncing = true;
    statusText.value = AppI18n.t('Syncing…', 'جارٍ المزامنة…');
    var failures = 0;
    // Each step is isolated: one failing source (e.g. Google sign-in not
    // configured or calendar permission denied) must not block the others.
    Future<void> step(Future<void> Function() fn) async {
      try {
        await fn();
      } catch (_) {
        failures++;
      }
    }

    try {
      await step(_syncCalendar);
      if (!api.isStandalone) {
        await step(() async {
          await api.syncEmailImap();
        });
      }
      await step(() async {
        final token = await getGmailAccessToken();
        if (token != null && token.isNotEmpty) await api.syncGmail(token);
      });
      await step(_drainNotifications);
      await step(_drainCalls);
      await step(() => CallRecordingSync.run(api));
      await step(checkProactiveAlerts);

      lastSyncedAt = DateTime.now();
      final hh = lastSyncedAt!.hour.toString().padLeft(2, '0');
      final mm = lastSyncedAt!.minute.toString().padLeft(2, '0');
      statusText.value = failures >= 3
          ? AppI18n.t('Offline', 'غير متصل')
          : AppI18n.t('Synced $hh:$mm', 'تمت المزامنة $hh:$mm');
    } catch (_) {
      statusText.value = AppI18n.t('Offline', 'غير متصل');
    } finally {
      _syncing = false;
      revision.value++;
    }
  }
}
