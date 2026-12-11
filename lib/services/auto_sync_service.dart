import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/assistant_models.dart';
import 'api_client.dart';
import 'device_bridge.dart';
import 'voice_service.dart';

class AutoSyncService with WidgetsBindingObserver {
  static const MethodChannel _notifChannel =
      MethodChannel('personal_assistant/notifications');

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
  DateTime? lastSyncedAt;
  final ValueNotifier<String> statusText = ValueNotifier<String>('Ready');

  final Set<String> _announcedApptAlerts = <String>{};
  final Set<int> _announcedCriticalIds = <int>{};
  final Set<String> _announcedRemindersToday = <String>{};

  AutoSyncService({
    required this.api,
    required this.device,
    this.onCriticalAlert,
  });

  void start() {
    WidgetsBinding.instance.addObserver(this);
    syncNow();
    _timer?.cancel();
    _alertTimer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => syncNow());
    _alertTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => checkProactiveAlerts(),
    );
  }

  void stop() {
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

  Future<String?> connectGmail() async {
    try {
      final account = await _googleSignIn.signIn();
      if (account == null) return 'Google sign-in was cancelled.';
      await syncNow();
      return null;
    } catch (e) {
      return 'Google Sign-In failed ($e). Check OAuth SHA-1 or use IMAP/App Password below.';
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

  Future<void> checkProactiveAlerts() async {
    final now = DateTime.now();

    // 1. Spoken + notification reminders 15 min & 5 min before appointments
    try {
      final appts = await api.fetchAppointments();
      for (final a in appts) {
        final start = DateTime.tryParse(a.startIso);
        if (start == null) continue;
        final mins = start.difference(now).inMinutes;
        if (mins >= 12 && mins <= 16) {
          final key = '${a.id}:15';
          if (_announcedApptAlerts.add(key)) {
            final msg =
                'Reminder: you have ${a.title}${a.withPerson.isNotEmpty ? ' with ${a.withPerson}' : ''} in 15 minutes.';
            await api.local.notifications.showInstant(
              id: 7000 + a.id,
              title: 'Upcoming in 15 min: ${a.title}',
              body: msg,
            );
            await VoiceService.speak(msg, vault: api.local.vault);
          }
        } else if (mins >= 1 && mins <= 6) {
          final key = '${a.id}:5';
          if (_announcedApptAlerts.add(key)) {
            final msg =
                'Heads up! You have ${a.title}${a.withPerson.isNotEmpty ? ' with ${a.withPerson}' : ''} in $mins minutes.';
            await api.local.notifications.showInstant(
              id: 7500 + a.id,
              title: 'Starting in $mins min: ${a.title}',
              body: msg,
            );
            await VoiceService.speak(msg, vault: api.local.vault);
          }
        }
      }
    } catch (_) {}

    // 2. Spoken daily/exercise reminders when HH:MM matches now
    try {
      final todayPrefix =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final nowHhmm =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      final rems = await api.fetchReminders();
      for (final r in rems) {
        final hhmm = (r['time_hhmm'] ?? '').toString().trim();
        final id = (r['id'] as int?) ?? 0;
        final key = '$todayPrefix:$id:$hhmm';
        if (hhmm == nowHhmm && _announcedRemindersToday.add(key)) {
          final title = (r['title'] ?? 'Reminder').toString();
          final lower = title.toLowerCase();
          final isExercise = lower.contains('exercise') ||
              lower.contains('workout') ||
              lower.contains('pushup') ||
              lower.contains('رياضة') ||
              lower.contains('تمرين');
          final spoken = isExercise
              ? "It's now time to exercise! Do 10 pushups, stretch, or start your workout now."
              : 'Reminder: $title';
          await api.local.notifications.showInstant(
            id: 8000 + id,
            title: isExercise ? 'Exercise Time!' : 'Personaa Reminder',
            body: spoken,
          );
          await VoiceService.speak(spoken, vault: api.local.vault);
        }
      }
    } catch (_) {}

    // 3. Critical unread messages -> voice prompt & interactive confirmation flow
    try {
      final msgs = await api.fetchMessages();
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
        final latest = unannouncedCritical.first;
        await api.local.notifications.showInstant(
          id: 9000 + latest.id,
          title: 'Critical Message (${unannouncedCritical.length})',
          body: '${latest.senderName}: ${latest.needsSummary}',
        );
        onCriticalAlert?.call(latest, unannouncedCritical.length);
      }
    } catch (_) {}

    // 4. Adaptive goal coaching tip (critical=4h, serious=12h, etc.)
    try {
      final updatedGoal = await api.refreshAdaptiveGoalTip();
      if (updatedGoal != null) {
        await api.local.notifications.showInstant(
          id: updatedGoal.id + 5000,
          title: 'Smart Tip (${updatedGoal.priority}): ${updatedGoal.title}',
          body: updatedGoal.lastTip,
        );
        await VoiceService.speak(
          'Goal tip for ${updatedGoal.title}: ${updatedGoal.lastTip}',
          vault: api.local.vault,
        );
      }
    } catch (_) {}
  }

  Future<void> syncNow() async {
    if (_syncing) return;
    _syncing = true;
    statusText.value = 'Syncing...';
    try {
      final events = await device.loadTodayCalendarEvents();
      final payload = events
          .where((e) => e.eventId != null && e.start != null && e.end != null)
          .map(
            (e) => {
              'external_id': e.eventId!,
              'title': e.title ?? 'Calendar Event',
              'start_iso': e.start!.toIso8601String().substring(0, 16),
              'end_iso': e.end!.toIso8601String().substring(0, 16),
            },
          )
          .toList();
      await api.syncCalendarEvents(payload);

      // Two-way calendar sync: push AI-booked appointments back to Android Calendar
      try {
        final prefs = await SharedPreferences.getInstance();
        final syncedIds =
            (prefs.getStringList('synced_to_device_cal_ids') ?? <String>[]).toSet();
        final appts = await api.fetchAppointments();
        for (final a in appts) {
          if (a.source == 'device_calendar') continue;
          if (syncedIds.contains('${a.id}')) continue;
          final s = DateTime.tryParse(a.startIso);
          final e = DateTime.tryParse(a.endIso);
          if (s != null && e != null) {
            final ok = await device.addEventToDeviceCalendar(
              title: a.title,
              start: s,
              end: e,
              description: a.withPerson.isNotEmpty ? 'With ${a.withPerson}' : '',
            );
            if (ok) syncedIds.add('${a.id}');
          }
        }
        await prefs.setStringList('synced_to_device_cal_ids', syncedIds.toList());
      } catch (_) {}

      if (!api.isStandalone) {
        await api.syncEmailImap();
      }

      final account = await _googleSignIn.signInSilently();
      if (account != null) {
        final auth = await account.authentication;
        if (auth.accessToken != null && auth.accessToken!.isNotEmpty) {
          await api.syncGmail(auth.accessToken!);
        }
      }

      try {
        final rawQueue =
            await _notifChannel.invokeMethod<String>('drainCapturedNotifications');
        if (rawQueue != null && rawQueue.isNotEmpty) {
          final items = jsonDecode(rawQueue) as List<dynamic>;
          for (final item in items) {
            final m = item as Map<String, dynamic>;
            await api.ingestMessage(
              channel: (m['channel'] ?? 'message') as String,
              senderName: (m['sender_name'] ?? 'Unknown') as String,
              senderAddress: (m['sender_address'] ?? 'Unknown') as String,
              subject: '',
              body: (m['body'] ?? '') as String,
              externalId: (m['external_id'] ?? '') as String,
            );
          }
        }
      } on PlatformException {
        // Not running on Android or notification access not yet granted.
      } on MissingPluginException {
        // Non-Android platform.
      }

      try {
        final rawCalls =
            await _notifChannel.invokeMethod<String>('drainCapturedCalls');
        if (rawCalls != null && rawCalls.isNotEmpty) {
          final calls = jsonDecode(rawCalls) as List<dynamic>;
          for (final item in calls) {
            final c = item as Map<String, dynamic>;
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
      }

      await checkProactiveAlerts();

      lastSyncedAt = DateTime.now();
      final hh = lastSyncedAt!.hour.toString().padLeft(2, '0');
      final mm = lastSyncedAt!.minute.toString().padLeft(2, '0');
      statusText.value = 'Synced $hh:$mm';
    } catch (_) {
      statusText.value = 'Offline';
    } finally {
      _syncing = false;
    }
  }
}
