import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/assistant_models.dart';

class ApiClient {
  String baseUrl;
  String apiToken;

  ApiClient({
    this.baseUrl = 'http://10.0.2.2:8000',
    this.apiToken = '',
  });

  Future<void> loadSavedSettings() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('backend_url') ?? baseUrl;
    apiToken = prefs.getString('api_token') ?? apiToken;
  }

  Future<void> saveConnectionSettings(String url, {String token = ''}) async {
    baseUrl = url.trim();
    apiToken = token.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('backend_url', baseUrl);
    await prefs.setString('api_token', apiToken);
  }

  Future<Map<String, dynamic>> testGeminiKey(String key) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/setup/test-gemini'),
          headers: _headers,
          body: jsonEncode({'gemini_api_key': key.trim()}),
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      return {'ok': false, 'detail': 'Server returned ${res.statusCode}'};
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (apiToken.isNotEmpty) 'X-PA-Token': apiToken,
      };

  Future<AssistantProfile> fetchProfile() async {
    final res = await http
        .get(Uri.parse('$baseUrl/profile'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to load profile (${res.statusCode})');
    }
    return AssistantProfile.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<AssistantProfile> updateProfile(Map<String, dynamic> fields) async {
    final res = await http
        .put(
          Uri.parse('$baseUrl/profile'),
          headers: _headers,
          body: jsonEncode(fields),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to update profile (${res.statusCode})');
    }
    return AssistantProfile.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<List<AssistantMessage>> fetchMessages() async {
    final res = await http
        .get(Uri.parse('$baseUrl/messages'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to load messages (${res.statusCode})');
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list
        .map((e) => AssistantMessage.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<AssistantMessage> ingestMessage({
    required String channel,
    required String senderName,
    required String senderAddress,
    required String subject,
    required String body,
    String externalId = '',
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/messages/ingest'),
          headers: _headers,
          body: jsonEncode({
            'channel': channel,
            'sender_name': senderName,
            'sender_address': senderAddress,
            'subject': subject,
            'body': body,
            'external_id': externalId,
          }),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('Failed to analyze message (${res.statusCode})');
    }
    return AssistantMessage.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<void> sendReply(int messageId, String replyText) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/messages/$messageId/send'),
          headers: _headers,
          body: jsonEncode({'reply_text': replyText}),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to send reply (${res.statusCode})');
    }
  }

  Future<List<CallLogEntry>> fetchCalls() async {
    final res = await http
        .get(Uri.parse('$baseUrl/calls'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to load calls (${res.statusCode})');
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list
        .map((e) => CallLogEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<AppointmentEntry>> fetchAppointments() async {
    final res = await http
        .get(Uri.parse('$baseUrl/appointments'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to load appointments (${res.statusCode})');
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list
        .map((e) => AppointmentEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<String> askAgent(String query) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agent/ask'),
          headers: _headers,
          body: jsonEncode({'query': query}),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('Agent request failed (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['reply'] ?? '') as String;
  }

  Future<List<LifeGoal>> fetchGoals() async {
    final res = await http
        .get(Uri.parse('$baseUrl/goals'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to load goals (${res.statusCode})');
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list.map((e) => LifeGoal.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<LifeGoal> createGoal({
    required String title,
    required String category,
    required String targetDate,
    required String reminderHhmm,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/goals'),
          headers: _headers,
          body: jsonEncode({
            'title': title,
            'category': category,
            'target_date': targetDate,
            'reminder_hhmm': reminderHhmm,
          }),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('Failed to create goal (${res.statusCode})');
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<LifeGoal> coachGoal(int goalId) async {
    final res = await http
        .post(Uri.parse('$baseUrl/goals/$goalId/coach'), headers: _headers)
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('Failed to get tip (${res.statusCode})');
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<LifeGoal> updateGoalProgress(int goalId, int progressPct) async {
    final res = await http
        .patch(
          Uri.parse('$baseUrl/goals/$goalId'),
          headers: _headers,
          body: jsonEncode({'progress_pct': progressPct}),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to update goal (${res.statusCode})');
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<void> deleteGoal(int goalId) async {
    final res = await http
        .delete(Uri.parse('$baseUrl/goals/$goalId'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to delete goal (${res.statusCode})');
    }
  }

  Future<int> syncCalendarEvents(List<Map<String, String>> events) async {
    if (events.isEmpty) return 0;
    final res = await http
        .post(
          Uri.parse('$baseUrl/sync/calendar'),
          headers: _headers,
          body: jsonEncode(events),
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) return 0;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['synced'] ?? 0) as int;
  }

  Future<int> syncGmail(String accessToken) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/sync/gmail'),
          headers: _headers,
          body: jsonEncode({'access_token': accessToken}),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) return 0;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['synced'] ?? 0) as int;
  }

  Future<List<Map<String, String>>> fetchKokoroVoices() async {
    final res = await http
        .get(Uri.parse('$baseUrl/voices/kokoro'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return [];
    final list = jsonDecode(res.body) as List<dynamic>;
    return list
        .map((e) => {
              'id': (e['id'] ?? '') as String,
              'label': (e['label'] ?? '') as String,
            })
        .toList();
  }

  Future<Map<String, dynamic>> freeCallTurn({
    required String callSid,
    required String callerNumber,
    required String speech,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/calls/free-turn'),
          headers: _headers,
          body: jsonEncode({
            'call_sid': callSid,
            'caller_number': callerNumber,
            'speech': speech,
          }),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('Free call failed (${res.statusCode})');
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }
}
