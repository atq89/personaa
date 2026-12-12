import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import 'app_i18n.dart';
import 'voice_service.dart';

/// Talks to the native "Hi Personaa" listener (WakeWordService.kt).
/// Modes: bundled (free offline model inside the app, default), speech (phone speech engine), porcupine (paid Picovoice key), app (only while open).
/// Locked: unlock (ask to unlock first, default), speak (answer anyway), verify (voice must match).
class WakeWordBridge {
  static const MethodChannel _ch = MethodChannel('personal_assistant/notifications');
  static bool get available => !kIsWeb && Platform.isAndroid;
  static DateTime? _snapshotAt;
  static DateTime? _configAt;

  static Future<T?> _call<T>(String method, [Map<String, dynamic>? args]) async {
    if (!available) return null;
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<Map<String, dynamic>> status() async {
    if (!available) return const {};
    try {
      return await _ch.invokeMapMethod<String, dynamic>('wakeStatus') ?? const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  /// Sends the saved choices, the PC server address and the language to the native service.
  static Future<void> pushConfig(ApiClient api) async {
    if (!available) return;
    final p = await SharedPreferences.getInstance();
    // Last position the phone already knows (no new GPS fix, no prompt): lets spoken weather/places questions use it.
    String loc = '';
    try {
      final pos = await Geolocator.getLastKnownPosition();
      if (pos != null) loc = '${pos.latitude.toStringAsFixed(4)},${pos.longitude.toStringAsFixed(4)}';
    } catch (_) {}
    // Same voice as the rest of the app (chosen in Settings > Assistant & voice).
    final engine = await VoiceService.getEngine();
    var openAiKey = '';
    if (engine == 'openai') {
      try {
        openAiKey = await api.local.vault.readSecret('openai_api_key');
      } catch (_) {}
    }
    await _call<bool>('wakeSetConfig', {
      'voice_engine': engine,
      'kokoro_voice': p.getString('kokoro_voice') ?? 'af_heart',
      'openai_voice': await VoiceService.getOpenAiVoice(),
      'openai_key': openAiKey,
      if (loc.isNotEmpty) 'loc': loc,
      if (loc.isNotEmpty) 'loc_at': DateTime.now().millisecondsSinceEpoch,
      'mode': p.getString('wake_mode') ?? 'bundled',
      'locked': p.getString('wake_locked') ?? 'unlock',
      'kws_sens': p.getString('wake_sens') ?? 'normal',
      'pico_key': p.getString('wake_pico') ?? '',
      'custom_phrase': p.getString('wake_phrase') ?? '',
      'lang': AppI18n.isAr ? 'ar' : 'en',
      'base_url': api.isStandalone ? '' : ApiClient.normalizeUrl(api.baseUrl),
      'token': api.apiToken,
    });
  }

  static Future<bool> isEnabled() async => (await status())['enabled'] == true;

  /// Turns the listener on (asks for the microphone first). Returns false if it could not start.
  static Future<bool> enable(ApiClient api) async {
    if (!available) return false;
    final perm = await Permission.microphone.request();
    if (!perm.isGranted) return false;
    await Permission.notification.request();
    await pushConfig(api);
    return (await _call<bool>('wakeStart')) ?? false;
  }

  static Future<void> disable() async {
    await _call<bool>('wakeStop');
  }

  static Future<void> restart(ApiClient api) async {
    await pushConfig(api);
    if (await isEnabled()) {
      await _call<bool>('wakeStop');
      await _call<bool>('wakeSetConfig', {'enabled': true});
      await _call<bool>('wakeStart');
    }
  }

  static Future<bool> savePpn(Uint8List bytes) async => (await _call<bool>('wakeSavePpn', {'bytes': bytes})) ?? false;
  static Future<void> enrollStart() async => _call<bool>('wakeEnrollStart');
  static Future<void> enrollClear() async => _call<bool>('wakeEnrollClear');

  /// Called by the background sync: keeps the PC address/token current and refreshes the phone-only summary.
  static Future<void> sync(ApiClient api) async {
    if (!available) return;
    final last = _configAt;
    if (last == null || DateTime.now().difference(last) > const Duration(minutes: 10)) {
      _configAt = DateTime.now();
      if (await isEnabled()) await pushConfig(api);
    }
    await pushSnapshot(api);
  }

  /// Phone-only mode: hands the native listener a ready summary to read (refreshed every ~5 min).
  static Future<void> pushSnapshot(ApiClient api) async {
    if (!available || !api.isStandalone) return;
    final last = _snapshotAt;
    if (last != null && DateTime.now().difference(last) < const Duration(minutes: 5)) return;
    if (!await isEnabled()) return;
    _snapshotAt = DateTime.now();
    try {
      final b = await api.local.buildBrief(withExtras: false);
      await _call<bool>('wakeSetConfig', {
        'snap_speech': b.speech,
        'snap_at': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }
}
