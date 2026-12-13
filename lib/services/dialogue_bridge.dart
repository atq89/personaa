import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';

/// Tells the phone how to continue a conversation with a caller who answers the missed-call message
/// (offer free times, book the one they pick, note "call me back"). The thinking happens on the PC server.
/// Modes: auto (answers and books by itself), ask (prepares the reply, you send it), off.
class DialogueBridge {
  static const MethodChannel _ch = MethodChannel('personal_assistant/notifications');
  static const _kMode = 'dialogue_mode';

  static Future<String> mode() async {
    final p = await SharedPreferences.getInstance();
    final m = p.getString(_kMode) ?? 'auto';
    return const ['auto', 'ask', 'off'].contains(m) ? m : 'auto';
  }

  static Future<void> setMode(String m) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kMode, const ['auto', 'ask', 'off'].contains(m) ? m : 'auto');
  }

  /// Sends the server address, token and mode to the native listener. Needs the PC server (it understands the replies).
  static Future<void> push(ApiClient api) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('dialogueSetConfig', {
        'base_url': api.isStandalone ? '' : ApiClient.normalizeUrl(api.baseUrl),
        'token': api.apiToken,
        'mode': await mode(),
      });
    } on MissingPluginException {
      // not Android / unit test
    } on PlatformException {
      // ignore
    }
  }
}
