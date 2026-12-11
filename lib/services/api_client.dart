import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/assistant_models.dart';
import 'device_bridge.dart';
import 'gemini_models.dart';
import 'local_engine.dart';

class ApiClient {
  String baseUrl;
  String apiToken;
  final LocalEngine local = LocalEngine();

  ApiClient({
    this.baseUrl = '',
    this.apiToken = '',
  });

  bool get isStandalone => baseUrl.trim().isEmpty;

  Future<void> loadSavedSettings() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('backend_url') ?? '';
    apiToken = prefs.getString('api_token') ?? '';
  }

  Future<void> saveConnectionSettings(String url, {String? token}) async {
    baseUrl = url.trim();
    if (token != null) {
      apiToken = token.trim();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('backend_url', baseUrl);
    await prefs.setString('api_token', apiToken);
  }

  Future<void> saveLocalGeminiKey(String key) async {
    await local.vault.writeSecret('gemini_api_key', key.trim());
  }

  Future<Map<String, dynamic>> testBackendConnection() async {
    if (isStandalone) {
      return {'ok': true, 'detail': 'Running standalone on phone (no server needed).'};
    }
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/health'), headers: _headers)
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        try {
          final data = jsonDecode(res.body) as Map<String, dynamic>;
          final model = (data['ollama_model'] ?? '').toString();
          final ollamaOk = data['ollama_connected'] == true;
          final kokoroOk = data['kokoro_available'] == true;
          if (model.isNotEmpty || data['mode'] == 'local_pc') {
            return {
              'ok': true,
              'detail': ollamaOk
                  ? 'Connected to PC Server (Local Ollama: $model, Kokoro: ${kokoroOk ? "ON" : "OFF"})'
                  : 'PC Server reachable, but Ollama is NOT running on PC (start Ollama first).',
            };
          }
        } catch (_) {}
        return {'ok': true, 'detail': 'Connected to Private PC Server!'};
      }
      return {'ok': false, 'detail': 'Server returned HTTP ${res.statusCode}'};
    } catch (e) {
      return {'ok': false, 'detail': 'Cannot reach $baseUrl ($e)'};
    }
  }

  Future<Map<String, dynamic>> testGeminiKey(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      return {'ok': false, 'detail': 'Please paste your Gemini API key first.'};
    }
    try {
      final directRes = await GeminiModelResolver.generateContent(
        apiKey: trimmed,
        payload: {
          'contents': [
            {
              'parts': [
                {'text': 'Reply with OK only.'}
              ]
            }
          ],
        },
        timeout: const Duration(seconds: 12),
      );
      if (directRes.statusCode == 200) {
        await saveLocalGeminiKey(trimmed);
        final activeModel = await GeminiModelResolver.getSavedModel();
        return {'ok': true, 'detail': 'Gemini API key verified ($activeModel)!'};
      }
      final body = jsonDecode(directRes.body) as Map<String, dynamic>;
      final errMsg = (body['error'] as Map<String, dynamic>?)?['message'] ??
          'HTTP ${directRes.statusCode}';
      return {'ok': false, 'detail': 'Gemini rejected key: $errMsg'};
    } catch (e) {
      return {'ok': false, 'detail': 'Network error testing Gemini: $e'};
    }
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (apiToken.isNotEmpty) 'X-PA-Token': apiToken,
      };

  Future<AssistantProfile> fetchProfile() async {
    if (isStandalone) return local.fetchProfile();
    final res = await http
        .get(Uri.parse('$baseUrl/profile'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to load profile (${res.statusCode})');
    }
    return AssistantProfile.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<AssistantProfile> updateProfile(Map<String, dynamic> fields) async {
    if (isStandalone) return local.updateProfile(fields);
    await local.updateProfile(fields);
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
    if (isStandalone) return local.fetchMessages();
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
    if (isStandalone) {
      return local.ingestMessage(
        channel: channel,
        senderName: senderName,
        senderAddress: senderAddress,
        subject: subject,
        body: body,
        externalId: externalId,
      );
    }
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

  Future<AssistantMessage> ingestVoiceMessage({
    required String channel,
    required String senderName,
    required String senderAddress,
    required Uint8List audioBytes,
    String mimeType = 'audio/ogg',
  }) async {
    if (isStandalone) {
      return local.ingestVoiceMessage(
        channel: channel,
        senderName: senderName,
        senderAddress: senderAddress,
        audioBytes: audioBytes,
        mimeType: mimeType,
      );
    }
    final res = await http
        .post(
          Uri.parse('$baseUrl/messages/ingest-voice'),
          headers: _headers,
          body: jsonEncode({
            'channel': channel,
            'sender_name': senderName,
            'sender_address': senderAddress,
            'audio_base64': base64Encode(audioBytes),
            'mime_type': mimeType,
          }),
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      throw Exception('Failed to transcribe voice message (${res.statusCode})');
    }
    return AssistantMessage.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<String> sendReply(
    int messageId,
    String replyText, {
    String? gmailAccessToken,
    AssistantMessage? message,
  }) async {
    if (isStandalone) {
      await local.sendReply(messageId, replyText);
      if (gmailAccessToken != null &&
          gmailAccessToken.isNotEmpty &&
          message != null &&
          message.channel == 'email') {
        final ok = await local.sendGmailReply(
          accessToken: gmailAccessToken,
          to: message.senderAddress,
          subject: message.subject,
          body: replyText,
        );
        if (ok) return 'gmail';
      }
      return 'local_only';
    }
    final res = await http
        .post(
          Uri.parse('$baseUrl/messages/$messageId/send'),
          headers: _headers,
          body: jsonEncode({'reply_text': replyText}),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('Failed to send reply (${res.statusCode})');
    }
    try {
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      return (data['sent_via'] ?? 'local_only').toString();
    } catch (_) {
      return 'local_only';
    }
  }

  Future<void> updateMessagePriority(int messageId, String priority) async {
    if (isStandalone) return local.updateMessagePriority(messageId, priority);
    final res = await http
        .patch(
          Uri.parse('$baseUrl/messages/$messageId'),
          headers: _headers,
          body: jsonEncode({'priority': priority}),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to update message priority (${res.statusCode})');
    }
  }

  Future<List<CallLogEntry>> fetchCalls() async {
    if (isStandalone) return local.fetchCalls();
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
    if (isStandalone) return local.fetchAppointments();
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

  Future<AppointmentEntry> bookAppointment({
    required String title,
    required String withPerson,
    required String startIso,
    int durationMinutes = 30,
    String source = 'manual',
  }) async {
    if (isStandalone) {
      return local.bookAppointment(
        title: title,
        withPerson: withPerson,
        startIso: startIso,
        durationMinutes: durationMinutes,
        source: source,
      );
    }
    final res = await http
        .post(
          Uri.parse('$baseUrl/appointments'),
          headers: _headers,
          body: jsonEncode({
            'title': title,
            'with_person': withPerson,
            'start_iso': startIso,
            'duration_minutes': durationMinutes,
            'source': source,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      String msg = 'HTTP ${res.statusCode}';
      try {
        msg = ((jsonDecode(res.body) as Map)['error'] ?? msg).toString();
      } catch (_) {}
      throw Exception(msg);
    }
    return AppointmentEntry.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<String> buildDailyBriefing({double? lat, double? lon}) async {
    if (isStandalone) return local.buildDailyBriefing(lat: lat, lon: lon);
    return askAgent(
      'Give me my daily briefing: unread emails/messages, calls, appointments, weather, prayer times, and top life goal tip.',
      lat: lat,
      lon: lon,
    );
  }

  Future<String> askAgent(
    String query, {
    double? lat,
    double? lon,
    DeviceBridge? device,
  }) async {
    if (isStandalone) return local.askAgent(query, lat: lat, lon: lon);
    final qLower = query.toLowerCase();
    final prof = await local.fetchProfile();

    final wantsDevices = [
      'device', 'devices', 'tv', 'ac', 'air', 'purifier', 'fridge', 'lock',
      'door', 'car', 'watch', 'home', 'smart', 'camera', 'مكيف', 'تلفزيون', 'قفل',
    ].any((w) => qLower.contains(w));
    final smartDevices = wantsDevices
        ? await local.fetchSmartDevices()
        : <Map<String, dynamic>>[];
    final deviceAction = (wantsDevices && smartDevices.isNotEmpty)
        ? await local.controlSmartDevice(query, smartDevices)
        : null;

    final wantsContacts = [
      'contact', 'contacts', 'phone', 'number', 'email', 'call', 'whatsapp',
      'رقم', 'هاتف', 'جهات الاتصال',
    ].any((w) => qLower.contains(w));
    final contactsSummary = <Map<String, String>>[];
    if (wantsContacts && device != null) {
      try {
        final contacts = await device.loadContacts();
        for (final c in contacts.take(30)) {
          contactsSummary.add({
            'name': c.displayName,
            if (c.phones.isNotEmpty) 'phone': c.phones.first.number,
            if (c.emails.isNotEmpty) 'email': c.emails.first.address,
          });
        }
      } catch (_) {}
    }

    final res = await http
        .post(
          Uri.parse('$baseUrl/agent/ask'),
          headers: _headers,
          body: jsonEncode({
            'query': query,
            if (lat != null) 'lat': lat,
            if (lon != null) 'lon': lon,
            'profile_hint': {
              'name': prof.name,
              'email': prof.email,
              'phone': prof.phone,
              'city': prof.city,
              'country': prof.country,
              'sleep_start': prof.sleepStart,
              'sleep_end': prof.sleepEnd,
              'assistant_style': prof.assistantStyle,
            },
            if (smartDevices.isNotEmpty) 'smart_devices': smartDevices,
            if (deviceAction != null) 'device_action': deviceAction,
            if (contactsSummary.isNotEmpty) 'phone_contacts': contactsSummary,
          }),
        )
        .timeout(const Duration(seconds: 60));
    if (res.statusCode != 200) {
      throw Exception('Agent request failed (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final rem = data['reminder'];
    if (rem is Map) {
      await local.notifications.scheduleDailyReminder(
        id: (rem['id'] as int?) ?? 901,
        title: 'Personaa Reminder',
        body: (rem['title'] ?? query).toString(),
        timeHhmm: (rem['time_hhmm'] ?? '18:00').toString(),
      );
    }
    return (data['reply'] ?? '') as String;
  }

  Future<List<LifeGoal>> fetchGoals() async {
    if (isStandalone) return local.fetchGoals();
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
    String priority = 'serious',
    String horizon = 'lifetime',
  }) async {
    if (isStandalone) {
      return local.createGoal(
        title: title,
        category: category,
        targetDate: targetDate,
        reminderHhmm: reminderHhmm,
        priority: priority,
        horizon: horizon,
      );
    }
    final res = await http
        .post(
          Uri.parse('$baseUrl/goals'),
          headers: _headers,
          body: jsonEncode({
            'title': title,
            'category': category,
            'target_date': targetDate,
            'reminder_hhmm': reminderHhmm,
            'priority': priority,
            'horizon': horizon,
          }),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('Failed to create goal (${res.statusCode})');
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<LifeGoal> coachGoal(int goalId) async {
    if (isStandalone) return local.coachGoal(goalId);
    final res = await http
        .post(Uri.parse('$baseUrl/goals/$goalId/coach'), headers: _headers)
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('Failed to get tip (${res.statusCode})');
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<LifeGoal?> refreshAdaptiveGoalTip() async {
    if (isStandalone) return local.maybeRefreshPeriodicGoalTips();
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/goals/refresh-adaptive'),
            headers: _headers,
            body: '{}',
          )
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final g = data['goal'];
      if (g is Map<String, dynamic>) return LifeGoal.fromJson(g);
    } catch (_) {}
    return null;
  }

  Future<List<Map<String, dynamic>>> fetchReminders() async {
    if (isStandalone) return local.fetchReminders();
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/reminders'), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return const [];
      final list = jsonDecode(res.body) as List<dynamic>;
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<LifeGoal> updateGoalProgress(int goalId, int progressPct) async {
    if (isStandalone) return local.updateGoalProgress(goalId, progressPct);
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
    if (isStandalone) return local.deleteGoal(goalId);
    final res = await http
        .delete(Uri.parse('$baseUrl/goals/$goalId'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Failed to delete goal (${res.statusCode})');
    }
  }

  Future<int> syncCalendarEvents(List<Map<String, String>> events) async {
    if (isStandalone) return local.syncCalendarEvents(events);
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
    if (isStandalone) return local.syncGmail(accessToken);
    final res = await http
        .post(
          Uri.parse('$baseUrl/sync/gmail'),
          headers: _headers,
          body: jsonEncode({'access_token': accessToken}),
        )
        .timeout(const Duration(seconds: 45));
    if (res.statusCode != 200) return 0;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['synced'] ?? 0) as int;
  }

  Future<Map<String, dynamic>> syncEmailImap({int limit = 50}) async {
    if (isStandalone) {
      return {
        'ok': false,
        'synced': 0,
        'detail': 'Connect PC Server to sync IMAP/Outlook/Gmail unread emails.',
      };
    }
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/sync/email'),
            headers: _headers,
            body: jsonEncode({'limit': limit}),
          )
          .timeout(const Duration(seconds: 90));
      if (res.statusCode != 200) {
        return {'ok': false, 'synced': 0, 'detail': 'HTTP ${res.statusCode}'};
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      return {
        'ok': true,
        'synced': data['synced'] ?? 0,
        'detail': (data['detail'] ?? 'Done').toString(),
      };
    } catch (e) {
      return {'ok': false, 'synced': 0, 'detail': 'Email sync error: $e'};
    }
  }

  Future<Map<String, dynamic>> testEmailImap() async {
    if (isStandalone) {
      return {
        'ok': false,
        'detail': 'Enter your PC Server URL first for IMAP/SMTP email sync.',
      };
    }
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/sync/email/test'),
            headers: _headers,
            body: '{}',
          )
          .timeout(const Duration(seconds: 45));
      if (res.statusCode != 200) {
        return {'ok': false, 'detail': 'HTTP ${res.statusCode}'};
      }
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (e) {
      return {'ok': false, 'detail': 'Email test error: $e'};
    }
  }

  Future<List<Map<String, String>>> fetchKokoroVoices() async {
    if (isStandalone) return LocalEngine.kokoroVoices;
    final res = await http
        .get(Uri.parse('$baseUrl/voices/kokoro'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return LocalEngine.kokoroVoices;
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
    if (isStandalone) {
      return local.freeCallTurn(
        callSid: callSid,
        callerNumber: callerNumber,
        speech: speech,
      );
    }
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

  Future<void> hangUpCall(String callSid) async {
    if (isStandalone) return local.hangUpCall(callSid);
    try {
      await http
          .post(
            Uri.parse('$baseUrl/calls/$callSid/hangup'),
            headers: _headers,
            body: '{}',
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }
}
