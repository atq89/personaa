import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Resolves, caches, and auto-updates the active Gemini model via ListModels
/// whenever the current default or cached model is retired or unavailable.
class GeminiModelResolver {
  static const String defaultModel = 'gemini-3.5-flash-lite';
  static const String _prefKey = 'gemini_active_model';

  static String _normalize(String model) =>
      model.trim().replaceFirst(RegExp(r'^models/'), '');

  static Future<String> getSavedModel() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = _normalize(prefs.getString(_prefKey) ?? '');
    return saved.isNotEmpty ? saved : defaultModel;
  }

  static Future<void> saveModel(String model) async {
    final clean = _normalize(model);
    if (clean.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKey, clean);
  }

  static bool _shouldRetryWithDiscovery(int statusCode, String body) {
    if (statusCode == 404) return true;
    if (statusCode == 400 || statusCode == 403) {
      final lower = body.toLowerCase();
      return lower.contains('no longer available') ||
          lower.contains('not found') ||
          lower.contains('not supported') ||
          lower.contains('deprecated') ||
          lower.contains('models/');
    }
    return false;
  }

  static int _scoreModel(String id) {
    final lower = id.toLowerCase();
    int score = 0;

    final verMatch = RegExp(r'gemini-(\d+)(?:\.(\d+))?').firstMatch(lower);
    if (verMatch != null) {
      final major = int.tryParse(verMatch.group(1) ?? '0') ?? 0;
      final minor = int.tryParse(verMatch.group(2) ?? '0') ?? 0;
      score += major * 10000 + minor * 100;
    } else if (lower.contains('latest')) {
      score += 25000;
    }

    if (lower.contains('flash-lite')) {
      score += 50;
    } else if (lower.contains('flash')) {
      score += 40;
    } else if (lower.contains('pro')) {
      score += 20;
    }

    if (lower.contains('exp') || lower.contains('preview')) {
      score -= 5;
    }
    return score;
  }

  static Future<List<String>> discoverModels(String apiKey) async {
    try {
      final res = await http
          .get(
            Uri.parse(
              'https://generativelanguage.googleapis.com/v1beta/models?pageSize=200',
            ),
            headers: {'x-goog-api-key': apiKey},
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final rawModels = data['models'] as List<dynamic>? ?? const [];
      final excluded = [
        'embedding',
        'aqa',
        'imagen',
        'veo',
        'tts',
        'audio',
        'robotics',
        'computer-use',
        'deep-research',
        'customtools',
      ];

      final candidates = <String>[];
      for (final item in rawModels) {
        if (item is! Map) continue;
        final id = _normalize((item['name'] ?? '').toString());
        if (!id.startsWith('gemini-')) continue;
        if (excluded.any((tag) => id.toLowerCase().contains(tag))) continue;
        final methods = (item['supportedGenerationMethods'] as List<dynamic>? ??
                const [])
            .map((e) => e.toString())
            .toList();
        if (!methods.contains('generateContent')) continue;
        candidates.add(id);
      }

      candidates.sort((a, b) => _scoreModel(b).compareTo(_scoreModel(a)));
      return candidates;
    } catch (_) {
      return const [];
    }
  }

  static Future<http.Response> _postGenerate(
    String model,
    String apiKey,
    Map<String, dynamic> payload,
    Duration timeout,
  ) {
    final clean = _normalize(model);
    return http
        .post(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/$clean:generateContent',
          ),
          // Key in a header (not the URL) so it never lands in proxy/server logs.
          headers: {'Content-Type': 'application/json', 'x-goog-api-key': apiKey},
          body: jsonEncode(payload),
        )
        .timeout(timeout);
  }

  /// Sends generateContent to the cached/default model; if that model is retired
  /// or unavailable, automatically queries ListModels, picks the newest working
  /// Gemini model, caches it, and returns its response.
  static Future<http.Response> generateContent({
    required String apiKey,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final current = await getSavedModel();
    final firstRes = await _postGenerate(current, apiKey, payload, timeout);
    if (firstRes.statusCode == 200 ||
        !_shouldRetryWithDiscovery(firstRes.statusCode, firstRes.body)) {
      return firstRes;
    }

    final discovered = await discoverModels(apiKey);
    var tried = 0;
    for (final candidate in discovered) {
      if (candidate == current) continue;
      if (tried >= 4) break;
      tried++;
      final retryRes =
          await _postGenerate(candidate, apiKey, payload, timeout);
      if (retryRes.statusCode == 200) {
        await saveModel(candidate);
        return retryRes;
      }
    }
    return firstRes;
  }
}

/// Resolves, caches, and auto-updates the active OpenAI chat model via /v1/models
/// whenever the current default or cached model is retired or unavailable.
class OpenAiModelResolver {
  static const String defaultModel = 'gpt-4o-mini';
  static const String _prefKey = 'openai_active_model';

  static Future<String> getSavedModel() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = (prefs.getString(_prefKey) ?? '').trim();
    return saved.isNotEmpty ? saved : defaultModel;
  }

  static Future<void> saveModel(String model) async {
    final clean = model.trim();
    if (clean.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKey, clean);
  }

  static bool _shouldRetryWithDiscovery(int statusCode, String body) {
    if (statusCode == 404) return true;
    if (statusCode == 400 || statusCode == 403) {
      final lower = body.toLowerCase();
      return lower.contains('model') ||
          lower.contains('deprecated') ||
          lower.contains('does not exist') ||
          lower.contains('no longer available');
    }
    return false;
  }

  static int _scoreModel(String id) {
    final lower = id.toLowerCase();
    int score = 0;
    final verMatch = RegExp(r'gpt-(\d+)(?:\.(\d+))?').firstMatch(lower);
    if (verMatch != null) {
      final major = int.tryParse(verMatch.group(1) ?? '0') ?? 0;
      final minor = int.tryParse(verMatch.group(2) ?? '0') ?? 0;
      score += major * 10000 + minor * 100;
    }
    if (lower.contains('mini')) {
      score += 50;
    } else if (lower.contains('nano')) {
      score += 45;
    } else if (lower.contains('4o')) {
      score += 35;
    }
    if (lower.contains('preview')) score -= 5;
    return score;
  }

  static Future<List<String>> discoverModels(String apiKey) async {
    try {
      final res = await http.get(
        Uri.parse('https://api.openai.com/v1/models'),
        headers: {'Authorization': 'Bearer $apiKey'},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final rawModels = data['data'] as List<dynamic>? ?? const [];
      const excluded = [
        'instruct',
        'realtime',
        'audio',
        'tts',
        'transcribe',
        'search',
        'image',
        'codex',
        'embedding',
      ];
      final candidates = <String>[];
      for (final item in rawModels) {
        if (item is! Map) continue;
        final id = (item['id'] ?? '').toString().trim();
        final lower = id.toLowerCase();
        if (!lower.startsWith('gpt-')) continue;
        if (excluded.any((tag) => lower.contains(tag))) continue;
        candidates.add(id);
      }
      candidates.sort((a, b) => _scoreModel(b).compareTo(_scoreModel(a)));
      return candidates;
    } catch (_) {
      return const [];
    }
  }

  /// Newer reasoning models (gpt-5*, o-series) reject `max_tokens` and custom
  /// `temperature`; translate the payload so discovery fallbacks still work.
  static Map<String, dynamic> _adaptPayload(String model, Map<String, dynamic> payload) {
    final body = Map<String, dynamic>.from(payload)..['model'] = model;
    final lower = model.toLowerCase();
    final isReasoning = RegExp(r'^(gpt-([5-9]|\d{2})|o\d)').hasMatch(lower);
    if (isReasoning) {
      if (body.containsKey('max_tokens')) {
        body['max_completion_tokens'] = body.remove('max_tokens');
      }
      body.remove('temperature');
    }
    return body;
  }

  static Future<http.Response> _postChat(
    String model,
    String apiKey,
    Map<String, dynamic> payload,
    Duration timeout,
  ) {
    final body = _adaptPayload(model, payload);
    return http
        .post(
          Uri.parse('https://api.openai.com/v1/chat/completions'),
          headers: {
            'Authorization': 'Bearer $apiKey',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(timeout);
  }

  static Future<http.Response> chatCompletion({
    required String apiKey,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final current = await getSavedModel();
    final firstRes = await _postChat(current, apiKey, payload, timeout);
    if (firstRes.statusCode == 200 ||
        !_shouldRetryWithDiscovery(firstRes.statusCode, firstRes.body)) {
      return firstRes;
    }

    final discovered = await discoverModels(apiKey);
    var tried = 0;
    for (final candidate in discovered) {
      if (candidate == current) continue;
      if (tried >= 4) break;
      tried++;
      final retryRes = await _postChat(candidate, apiKey, payload, timeout);
      if (retryRes.statusCode == 200) {
        await saveModel(candidate);
        return retryRes;
      }
    }
    return firstRes;
  }
}
