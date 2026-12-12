import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'secure_vault.dart';

/// Speaks assistant replies aloud using:
/// 1) PC Server Kokoro Neural TTS (when PC Server URL is configured),
/// 2) ChatGPT Neural TTS (when OpenAI API key is set),
/// 3) Android built-in TextToSpeech (English & Arabic) fallback.
class VoiceService {
  static const MethodChannel _channel =
      MethodChannel('personal_assistant/voice');
  static const String _prefEnabled = 'voice_enabled';
  static const String _prefVoice = 'openai_tts_voice';
  static const String _prefEngine = 'voice_engine';
  static const List<String> openAiVoices = [
    'nova',
    'alloy',
    'echo',
    'fable',
    'onyx',
    'shimmer',
  ];

  static Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefEnabled) ?? true;
  }

  static Future<void> setEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefEnabled, enabled);
    if (!enabled) await stop();
  }

  static Future<String> getOpenAiVoice() async {
    final prefs = await SharedPreferences.getInstance();
    final v = (prefs.getString(_prefVoice) ?? 'nova').trim();
    return openAiVoices.contains(v) ? v : 'nova';
  }

  static Future<void> setOpenAiVoice(String voice) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefVoice, openAiVoices.contains(voice) ? voice : 'nova');
  }

  /// Which voice speaks: 'pc' (Kokoro/Piper on the PC), 'openai' (ChatGPT voice) or 'phone' (built-in).
  /// Empty means it was never chosen: the old automatic order is used (PC, then ChatGPT, then phone).
  static Future<String> getEngine() async {
    final prefs = await SharedPreferences.getInstance();
    final v = (prefs.getString(_prefEngine) ?? '').trim();
    return const ['pc', 'openai', 'phone'].contains(v) ? v : '';
  }

  static Future<void> setEngine(String engine) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefEngine, const ['pc', 'openai', 'phone'].contains(engine) ? engine : 'phone');
  }

  static Future<void> stop() async {
    try {
      await _channel.invokeMethod('stop');
    } on MissingPluginException {
      // Non-Android / unit test environment.
    } on PlatformException {
      // Ignore playback stop errors.
    }
  }

  static Future<bool> _playAudioBytes(Uint8List bytes, String ext) async {
    if (bytes.isEmpty) return false;
    final dir = Directory.systemTemp;
    // Remove leftovers from interrupted playbacks so the cache never grows.
    try {
      final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
      for (final f in dir.listSync().whereType<File>()) {
        final name = f.uri.pathSegments.isEmpty ? '' : f.uri.pathSegments.last;
        if (name.startsWith('personaa_tts_') && f.statSync().modified.isBefore(cutoff)) {
          f.deleteSync();
        }
      }
    } catch (_) {}
    final file = File(
      '${dir.path}/personaa_tts_${DateTime.now().millisecondsSinceEpoch}.$ext',
    );
    await file.writeAsBytes(bytes, flush: true);
    final ok = await _channel.invokeMethod<bool>('playFile', {'path': file.path});
    return ok ?? true;
  }

  static String _sanitizeForSpeech(String text) {
    var out = text.replaceAll(RegExp(r'https?://\S+'), ' ');
    out = out.replaceAll(RegExp(r'[*_`#~|•→←<>]+'), ' ');
    out = out.replaceAll(RegExp(r'->|=>'), ', ');
    // Strip emojis & non-speakable symbol blocks while keeping Arabic, Latin, digits, basic punctuation
    out = out.replaceAll(
      RegExp(r"[^\u0600-\u06FFA-Za-z0-9\s.,!?'،؛:\-\(\)%&]"),
      ' ',
    );
    return out.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static Future<void> speak(
    String text, {
    required SecureVault vault,
    String? kokoroVoice,
    bool force = false,
  }) async {
    final clean = _sanitizeForSpeech(text);
    if (clean.isEmpty) return;
    if (!force && !(await isEnabled())) return;

    final spoken = clean.length > 1200 ? clean.substring(0, 1200) : clean;
    final prefs = await SharedPreferences.getInstance();
    final chosenKokoro =
        (kokoroVoice ?? prefs.getString('kokoro_voice') ?? 'af_heart').trim();
    final engine = (prefs.getString(_prefEngine) ?? '').trim();
    final tryPc = engine.isEmpty || engine == 'pc';
    final tryOpenAi = engine.isEmpty || engine == 'openai';
    final baseUrl = (prefs.getString('backend_url') ?? '').trim().replaceAll(RegExp(r'/+$'), '');
    final apiToken = (prefs.getString('api_token') ?? '').trim();

    // 1. Try PC Server dynamic local TTS (Kokoro for English + Piper for Arabic)
    if (tryPc && baseUrl.isNotEmpty) {
      try {
        final res = await http
            .post(
              Uri.parse('$baseUrl/tts/kokoro'),
              headers: {
                'Content-Type': 'application/json',
                if (apiToken.isNotEmpty) 'X-PA-Token': apiToken,
              },
              body: jsonEncode({
                'text': spoken,
                'voice': chosenKokoro.isEmpty ? 'af_heart' : chosenKokoro,
              }),
            )
            .timeout(const Duration(seconds: 15));
        if (res.statusCode == 200 && res.bodyBytes.length > 100) {
          final isWav = res.headers['content-type']?.contains('wav') ?? true;
          if (await _playAudioBytes(res.bodyBytes, isWav ? 'wav' : 'mp3')) {
            return;
          }
        }
      } catch (_) {}
    }

    // 2. Try ChatGPT Neural TTS when OpenAI API key is set
    final openAiKey = tryOpenAi ? await vault.readSecret('openai_api_key') : '';
    if (openAiKey.isNotEmpty) {
      final voice = await getOpenAiVoice();
      for (final model in const ['gpt-4o-mini-tts', 'tts-1']) {
        try {
          final res = await http
              .post(
                Uri.parse('https://api.openai.com/v1/audio/speech'),
                headers: {
                  'Authorization': 'Bearer $openAiKey',
                  'Content-Type': 'application/json',
                },
                body: jsonEncode({
                  'model': model,
                  'voice': voice,
                  'input': spoken,
                }),
              )
              .timeout(const Duration(seconds: 15));
          if (res.statusCode == 200 &&
              await _playAudioBytes(res.bodyBytes, 'mp3')) {
            return;
          }
          if (res.statusCode != 404 && res.statusCode != 400) break;
        } catch (_) {
          break;
        }
      }
    }

    // 3. Fallback: Android built-in TextToSpeech (supports Arabic & English)
    try {
      await _channel.invokeMethod('speakText', {'text': spoken});
    } on MissingPluginException {
      // Non-Android / unit test environment.
    } on PlatformException {
      // Ignore TTS errors.
    }
  }
}
