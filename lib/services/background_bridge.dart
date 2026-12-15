import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which notifications Personaa may post while the app is closed. Read in the background engine every minute, so a
/// change in Settings applies at once. Inside the open app everything stays as it was.
class BgOptions {
  static const String prefCritical = 'bg_notify_critical';
  static const String prefTips = 'bg_notify_tips';
  static const String prefDocs = 'bg_notify_docs';
  static const String prefAppts = 'bg_notify_appts';
  static const String prefHeartbeat = 'pa_ui_heartbeat';

  /// True only inside the headless engine that the background service starts.
  static bool background = false;
  static bool critical = true;
  static bool tips = true;
  static bool docs = true;
  static bool appts = true;

  /// A category is allowed in the open app always, and in the background only when its switch is on.
  static bool allow(bool category) => !background || category;

  static Future<void> load(SharedPreferences p) async {
    critical = p.getBool(prefCritical) ?? true;
    tips = p.getBool(prefTips) ?? true;
    docs = p.getBool(prefDocs) ?? true;
    appts = p.getBool(prefAppts) ?? true;
  }
}

class BackgroundStatus {
  const BackgroundStatus({this.enabled = false, this.running = false, this.batteryExempt = false, this.supported = false});
  final bool enabled;
  final bool running;
  final bool batteryExempt;
  final bool supported;
}

/// Settings-side controls for the background service (Android only).
class BackgroundBridge {
  static const MethodChannel _ch = MethodChannel('personal_assistant/background');

  static bool get _android => !kIsWeb && Platform.isAndroid;

  static Future<BackgroundStatus> status() async {
    if (!_android) return const BackgroundStatus();
    try {
      final m = await _ch.invokeMapMethod<String, dynamic>('status');
      if (m == null) return const BackgroundStatus();
      return BackgroundStatus(
        enabled: m['enabled'] == true,
        running: m['running'] == true,
        batteryExempt: m['batteryExempt'] == true,
        supported: true,
      );
    } on MissingPluginException {
      return const BackgroundStatus();
    } on PlatformException {
      return const BackgroundStatus();
    }
  }

  static Future<void> setEnabled(bool on) async {
    if (!_android) return;
    try {
      await _ch.invokeMethod<bool>('setEnabled', {'on': on});
    } on MissingPluginException {
      // Not Android.
    } on PlatformException {
      // Service could not start; status() shows the real state.
    }
  }

  static Future<bool> requestBatteryExemption() async {
    if (!_android) return false;
    try {
      return (await _ch.invokeMethod<bool>('requestBatteryExemption')) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> getFlag(String key) async {
    final p = await SharedPreferences.getInstance();
    return p.getBool(key) ?? true;
  }

  static Future<void> setFlag(String key, bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(key, v);
  }
}
