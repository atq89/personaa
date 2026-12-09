import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'api_client.dart';
import 'device_bridge.dart';

class AutoSyncService with WidgetsBindingObserver {
  static const MethodChannel _notifChannel =
      MethodChannel('personal_assistant/notifications');

  final ApiClient api;
  final DeviceBridge device;
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    scopes: const ['https://www.googleapis.com/auth/gmail.readonly'],
  );

  Timer? _timer;
  bool _syncing = false;
  DateTime? lastSyncedAt;
  final ValueNotifier<String> statusText = ValueNotifier<String>('Ready');

  AutoSyncService({required this.api, required this.device});

  void start() {
    WidgetsBinding.instance.addObserver(this);
    syncNow();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => syncNow());
  }

  void stop() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      syncNow();
    }
  }

  Future<bool> connectGmail() async {
    final account = await _googleSignIn.signIn();
    if (account == null) return false;
    await syncNow();
    return true;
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

      await api.local.maybeRefreshPeriodicGoalTips();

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
