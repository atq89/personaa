import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';
import 'app_i18n.dart';
import 'auto_sync_service.dart';
import 'background_bridge.dart';
import 'device_bridge.dart';

/// Runs inside the headless engine that BackgroundService (Android) starts after the app is closed. It repeats what the open
/// app's timers do: sync every 5 minutes (15 on mobile data) and check alerts every minute, and posts the notifications.
/// While the open app is alive it writes a heartbeat and this runner waits, so nothing is done twice.
class BackgroundRunner {
  static const int _heartbeatFreshMs = 150000;
  static bool _started = false;
  static int _tick = 0;
  static bool _busy = false;

  static Future<void> run() async {
    if (_started) return;
    _started = true;
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    BgOptions.background = true;
    try {
      await AppI18n.load();
    } catch (_) {}
    final api = ApiClient();
    final sync = AutoSyncService(api: api, device: DeviceBridge());
    Timer.periodic(const Duration(minutes: 1), (_) => _cycle(api, sync));
    unawaited(_cycle(api, sync));
  }

  static Future<void> _cycle(ApiClient api, AutoSyncService sync) async {
    if (_busy) return;
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final beat = prefs.getInt(BgOptions.prefHeartbeat) ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - beat < _heartbeatFreshMs) return; // the open app is doing the work
      await BgOptions.load(prefs);
      await api.loadSavedSettings();
      final profile = await api.fetchProfile();
      if (!profile.setupCompleted) return;
      _tick++;
      final metered = await sync.meteredNow();
      final syncEvery = metered ? 15 : 5;
      final alertEvery = metered ? 5 : 1;
      if (_tick % syncEvery == 1) {
        await sync.syncNow();
      } else if (_tick % alertEvery == 0) {
        await sync.checkProactiveAlerts();
      }
    } catch (_) {
      // Next minute tries again.
    } finally {
      _busy = false;
    }
  }
}
