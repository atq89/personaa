import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'secure_vault.dart';

/// Speaks assistant replies aloud using ChatGPT neural voice (OpenAI TTS)
/// when an OpenAI API key is configured, falling back to Android's built-in
/// TextToSpeech (English & Arabic) when using Gemini or offline.
class VoiceService {
  static const MethodChannel _channel =
      MethodChannel('personal_assistant/voice');
  static const String _prefEnabled = 'voice_enabled';
  static const String _prefVoice = 'openai_tts_voice';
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

  static Future<void> stop() async {
    try {
      await _channel.invokeMethod('stop');
    } on MissingPluginException {
      // Non-Android / unit test environment.
    } on PlatformException {
      // Ignore playback stop errors.
    }
  }

  static Future<void> speak(
    String text, {
    required SecureVault vault,
    bool force = false,
  }) async {
    final clean = text.trim();
    if (clean.isEmpty) return;
    if (!force && !(await isEnabled())) return;

    final spoken = clean.length > 1200 ? clean.substring(0, 1200) : clean;
    final openAiKey = await vault.readSecret('openai_api_key');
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
          if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
            final file = File(
              '${Directory.systemTemp.path}/personaa_tts_${DateTime.now().millisecondsSinceEpoch}.mp3',
            );
            await file.writeAsBytes(res.bodyBytes, flush: true);
            await _channel.invokeMethod('playFile', {'path': file.path});
            return;
          }
          if (res.statusCode != 404 && res.statusCode != 400) break;
        } catch (_) {
          break;
        }
      }
    }

    try {
      await _channel.invokeMethod('speakText', {'text': spoken});
    } on MissingPluginException {
      // Non-Android / unit test environment.
    } on PlatformException {
      // Ignore TTS errors.
    }
  }
}
