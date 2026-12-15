import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/assistant_models.dart';
import '../models/call_archive_models.dart';
import 'app_i18n.dart';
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

  /// Accepts what people actually paste ("abc.trycloudflare.com/", spaces,
  /// missing https://) and returns a clean base URL without trailing slash.
  static String normalizeUrl(String raw) {
    var u = raw.trim().replaceAll(RegExp(r'\s+'), '');
    if (u.isEmpty) return '';
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(u)) {
      final isLocal = RegExp(r'^(localhost|127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)').hasMatch(u);
      u = '${isLocal ? 'http' : 'https'}://$u';
    }
    return u.replaceAll(RegExp(r'/+$'), '');
  }

  String get _base => normalizeUrl(baseUrl);

  /// Reads the pairing QR shown by start_pc_server.bat:
  /// personaa://pair?url=...&token=...  (JSON {"url":..,"token":..} also accepted).
  static ({String url, String token})? parsePairingCode(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    String url = '';
    String token = '';
    if (text.startsWith('{')) {
      try {
        final m = jsonDecode(text);
        if (m is Map) {
          url = (m['url'] ?? '').toString();
          token = (m['token'] ?? '').toString();
        }
      } catch (_) {}
    } else {
      final uri = Uri.tryParse(text);
      if (uri != null && uri.scheme == 'personaa' && uri.host == 'pair') {
        url = uri.queryParameters['url'] ?? '';
        token = uri.queryParameters['token'] ?? '';
      }
    }
    url = normalizeUrl(url);
    if (!url.startsWith('http') || token.trim().isEmpty) return null;
    return (url: url, token: token.trim());
  }

  /// Scans the PC's pairing QR, saves URL + token and tests the connection.
  /// Returns a message for the user, or null when the scan was cancelled.
  Future<({bool ok, String message})?> pairWithQr(DeviceBridge device) async {
    final raw = await device.scanQrCode();
    if (raw.isEmpty) return null;
    final code = parsePairingCode(raw);
    if (code == null) {
      return (
        ok: false,
        message: AppI18n.t(
          'This is not a Personaa pairing code. Scan the QR shown by start_pc_server.bat.',
          'هذا ليس رمز ربط بيرسونا. امسح الرمز الذي يظهره start_pc_server.bat.',
        ),
      );
    }
    await saveConnectionSettings(code.url, token: code.token);
    final res = await testBackendConnection();
    return (ok: res['ok'] == true, message: (res['detail'] ?? '').toString());
  }

  /// Turns HTTP failures into a message a user can act on.
  static String describeHttpError(String what, int code) {
    switch (code) {
      case 401:
      case 403:
        return '$what: the PC Server rejected the API token (X-PA-Token). Copy the token shown in the server window into Settings.';
      case 404:
        return '$what: endpoint not found. Restart start_pc_server.bat so the PC Server is up to date.';
      case 502:
      case 503:
      case 504:
      case 521:
      case 523:
      case 530:
        return '$what: the PC Server or its tunnel is offline (HTTP $code). Start start_pc_server.bat and paste the new tunnel URL if it changed.';
      default:
        return '$what failed (HTTP $code).';
    }
  }

  Never _fail(String what, http.Response res) {
    var detail = '';
    try {
      final body = jsonDecode(res.body);
      if (body is Map && body['error'] != null) detail = ' ${body['error']}';
    } catch (_) {}
    throw Exception('${describeHttpError(what, res.statusCode)}$detail');
  }

  Future<void> loadSavedSettings() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = normalizeUrl(prefs.getString('backend_url') ?? '');
    apiToken = prefs.getString('api_token') ?? '';
  }

  Future<void> saveConnectionSettings(String url, {String? token}) async {
    baseUrl = normalizeUrl(url);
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
          .get(Uri.parse('$_base/health'), headers: _headers)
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
      return {'ok': false, 'detail': describeHttpError('Connection test', res.statusCode)};
    } catch (e) {
      return {'ok': false, 'detail': 'Cannot reach $_base. Check the URL, your internet, and that start_pc_server.bat is running. ($e)'};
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
        .get(Uri.parse('$_base/profile'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Load profile', res);
    }
    return AssistantProfile.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<AssistantProfile> updateProfile(Map<String, dynamic> fields) async {
    if (isStandalone) return local.updateProfile(fields);
    await local.updateProfile(fields);
    final res = await http
        .put(
          Uri.parse('$_base/profile'),
          headers: _headers,
          body: jsonEncode(fields),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Update profile', res);
    }
    return AssistantProfile.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// [limit] asks the PC server for only the newest N messages (background checks use it to save mobile data).
  Future<List<AssistantMessage>> fetchMessages({int? limit}) async {
    if (isStandalone) return local.fetchMessages();
    final res = await http
        .get(Uri.parse(limit == null ? '$_base/messages' : '$_base/messages?limit=$limit'), headers: _headers)
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      _fail('Load messages', res);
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
    bool isGroup = false,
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
          Uri.parse('$_base/messages/ingest'),
          headers: _headers,
          body: jsonEncode({
            'channel': channel,
            'sender_name': senderName,
            'sender_address': senderAddress,
            'subject': subject,
            'body': body,
            'external_id': externalId,
            'is_group': isGroup,
          }),
        )
        // Local LLM analysis on the PC can take up to ~60s.
        .timeout(const Duration(seconds: 75));
    if (res.statusCode != 200) {
      _fail('Analyze message', res);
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
          Uri.parse('$_base/messages/ingest-voice'),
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
      _fail('Transcribe voice message', res);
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
          Uri.parse('$_base/messages/$messageId/send'),
          headers: _headers,
          body: jsonEncode({'reply_text': replyText}),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      _fail('Send reply', res);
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
          Uri.parse('$_base/messages/$messageId'),
          headers: _headers,
          body: jsonEncode({'priority': priority}),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Update message priority', res);
    }
  }

  Future<List<CallLogEntry>> fetchCalls() async {
    if (isStandalone) return local.fetchCalls();
    final res = await http
        .get(Uri.parse('$_base/calls'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Load calls', res);
    }
    final list = jsonDecode(res.body) as List<dynamic>;
    return list
        .map((e) => CallLogEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<AppointmentEntry>> fetchAppointments() async {
    if (isStandalone) return local.fetchAppointments();
    final res = await http
        .get(Uri.parse('$_base/appointments'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Load appointments', res);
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
          Uri.parse('$_base/appointments'),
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
    List<Map<String, String>> history = const [],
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
          Uri.parse('$_base/agent/ask'),
          headers: _headers,
          body: jsonEncode({
            'query': query,
            'lat': ?lat,
            'lon': ?lon,
            if (history.isNotEmpty)
              'history': [
                for (final h in history) {'role': h['role'] ?? 'user', 'text': h['text'] ?? ''},
              ],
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
            'device_action': ?deviceAction,
            if (contactsSummary.isNotEmpty) 'phone_contacts': contactsSummary,
          }),
        )
        .timeout(const Duration(seconds: 200));
    if (res.statusCode != 200) {
      _fail('Agent request', res);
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

  /// A short-lived download link for a document the PC built (Word / PowerPoint / Excel).
  Future<Uri> documentLink(String id) async {
    final res = await http
        .get(Uri.parse('$_base/documents/${Uri.encodeComponent(id)}/link'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      _fail('Document link', res);
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return Uri.parse('$_base${data['path']}');
  }

  Future<List<LifeGoal>> fetchGoals() async {
    if (isStandalone) return local.fetchGoals();
    final res = await http
        .get(Uri.parse('$_base/goals'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Load goals', res);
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
          Uri.parse('$_base/goals'),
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
      _fail('Create goal', res);
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<LifeGoal> coachGoal(int goalId) async {
    if (isStandalone) return local.coachGoal(goalId);
    final res = await http
        .post(Uri.parse('$_base/goals/$goalId/coach'), headers: _headers)
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      _fail('Get tip', res);
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<LifeGoal?> refreshAdaptiveGoalTip() async {
    if (isStandalone) return local.maybeRefreshPeriodicGoalTips();
    try {
      final res = await http
          .post(
            Uri.parse('$_base/goals/refresh-adaptive'),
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
          .get(Uri.parse('$_base/reminders'), headers: _headers)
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
          Uri.parse('$_base/goals/$goalId'),
          headers: _headers,
          body: jsonEncode({'progress_pct': progressPct}),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Update goal', res);
    }
    return LifeGoal.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<void> deleteGoal(int goalId) async {
    if (isStandalone) return local.deleteGoal(goalId);
    await local.notifications.cancel(goalId);
    await local.notifications.cancel(goalId + 5000);
    final res = await http
        .delete(Uri.parse('$_base/goals/$goalId'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      _fail('Delete goal', res);
    }
  }

  Future<int> syncCalendarEvents(List<Map<String, String>> events) async {
    if (isStandalone) return local.syncCalendarEvents(events);
    if (events.isEmpty) return 0;
    final res = await http
        .post(
          Uri.parse('$_base/sync/calendar'),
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
          Uri.parse('$_base/sync/gmail'),
          headers: _headers,
          body: jsonEncode({'access_token': accessToken}),
        )
        .timeout(const Duration(seconds: 150));
    if (res.statusCode != 200) return 0;
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['synced'] ?? 0) as int;
  }

  Future<Map<String, dynamic>> syncEmailImap({int limit = 200}) async {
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
            Uri.parse('$_base/sync/email'),
            headers: _headers,
            body: jsonEncode({'limit': limit}),
          )
          .timeout(const Duration(seconds: 150));
      if (res.statusCode != 200) {
        return {'ok': false, 'synced': 0, 'detail': describeHttpError('Email sync', res.statusCode)};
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
            Uri.parse('$_base/sync/email/test'),
            headers: _headers,
            body: '{}',
          )
          .timeout(const Duration(seconds: 45));
      if (res.statusCode != 200) {
        return {'ok': false, 'detail': describeHttpError('Email test', res.statusCode)};
      }
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (e) {
      return {'ok': false, 'detail': 'Email test error: $e'};
    }
  }

  // ---------------------------------------------------------------- call archive (PC server only)

  void _needPc() {
    if (isStandalone) {
      throw Exception(AppI18n.t('Call transcripts need your PC server (Settings > Connections).', 'نسخ المكالمات يحتاج خادم الكمبيوتر (الإعدادات > الاتصال).'));
    }
  }

  Future<Map<String, dynamic>> _callJson(String method, String path, {Object? body, int seconds = 30}) async {
    _needPc();
    final uri = Uri.parse('$_base$path');
    final http.Response res;
    switch (method) {
      case 'POST':
        res = await http.post(uri, headers: _headers, body: jsonEncode(body ?? {})).timeout(Duration(seconds: seconds));
      case 'DELETE':
        res = await http.delete(uri, headers: _headers).timeout(Duration(seconds: seconds));
      default:
        res = await http.get(uri, headers: _headers).timeout(Duration(seconds: seconds));
    }
    if (res.statusCode != 200) _fail('Call archive', res);
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
  }

  /// Where the PC saves documents and whether it also copies them to Google Drive.
  Future<Map<String, dynamic>> documentSettings() => _callJson('GET', '/documents/settings', seconds: 10);
  Future<Map<String, dynamic>> saveDocumentSettings(Map<String, dynamic> patch) =>
      _callJson('POST', '/documents/settings', body: patch, seconds: 15);
  /// Conversation chains (PC mode): [status] is '' (all), 'active' (open / waiting / with someone else), or one status.
  Future<List<Map<String, dynamic>>> fetchThreads({String status = 'active'}) async {
    if (isStandalone) return const [];
    final res = await http
        .get(Uri.parse('$_base/threads?status=$status'), headers: _headers)
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      _fail('Load conversations', res);
    }
    return [for (final e in jsonDecode(res.body) as List<dynamic>) if (e is Map) Map<String, dynamic>.from(e)];
  }

  /// One chain with every message in it, including the original text of each.
  Future<Map<String, dynamic>> fetchThread(String id) => _callJson('GET', '/threads/${Uri.encodeComponent(id)}', seconds: 20);

  Future<Map<String, dynamic>> setThreadStatus(String id, String status, {String owner = '', String note = ''}) =>
      _callJson('POST', '/threads/${Uri.encodeComponent(id)}/status', body: {'status': status, 'owner': owner, 'note': note}, seconds: 15);

  /// The latest document the PC is building (or finished) in the background; {"job": null} when none.
  Future<Map<String, dynamic>> documentJob() => _callJson('GET', '/documents/job', seconds: 10);
  Future<Map<String, dynamic>> driveConnect() => _callJson('POST', '/drive/connect', seconds: 15);
  Future<Map<String, dynamic>> driveDisconnect() => _callJson('POST', '/drive/disconnect', seconds: 15);

  Future<CallArchiveSettings> fetchCallSettings() async =>
      CallArchiveSettings.fromJson(await _callJson('GET', '/call-archive/settings', seconds: 10));

  Future<CallArchiveSettings> saveCallSettings(Map<String, dynamic> patch) async {
    await _callJson('POST', '/call-archive/settings', body: patch);
    return fetchCallSettings();
  }

  Future<List<CallArchiveItem>> fetchCallArchive({String q = ''}) async {
    final j = await _callJson('GET', q.trim().isEmpty ? '/call-archive' : '/call-archive?q=${Uri.encodeQueryComponent(q.trim())}');
    return [
      for (final e in (j['items'] as List? ?? const []))
        if (e is Map) CallArchiveItem.fromJson(Map<String, dynamic>.from(e)),
    ];
  }

  Future<CallArchiveRecord> fetchCallRecord(String id) async =>
      CallArchiveRecord.fromJson(await _callJson('GET', '/call-archive/$id'));

  Future<void> deleteCallRecord(String id) async => _callJson('DELETE', '/call-archive/$id');

  Future<void> retryCallRecord(String id) async => _callJson('POST', '/call-archive/$id/retry');

  Future<void> requestCallTranslation(String id, String to) async =>
      _callJson('POST', '/call-archive/$id/translate', body: {'to': to});

  /// Adds (or dismisses) one suggestion: the PC creates the appointment, reminder or goal.
  Future<void> applyCallSuggestion(String id, String suggestionId, {bool dismiss = false}) async =>
      _callJson('POST', '/call-archive/$id/suggestion', body: {'suggestion_id': suggestionId, 'action': dismiss ? 'dismiss' : 'add'});

  /// Sends one recording to the PC for transcription. The same recording (same [key]) is never processed twice.
  Future<void> uploadCallAudio(
    Uint8List bytes, {
    required String source,
    required String key,
    required String fileName,
    String startedIso = '',
    String callerName = '',
    String callerNumber = '',
  }) async {
    _needPc();
    final q = {
      'source': source,
      'key': key,
      'name': fileName,
      if (startedIso.isNotEmpty) 'started': startedIso,
      if (callerName.isNotEmpty) 'caller_name': callerName,
      if (callerNumber.isNotEmpty) 'caller_number': callerNumber,
    };
    final res = await http
        .post(
          Uri.parse('$_base/call-archive/upload').replace(queryParameters: q),
          headers: {..._headers, 'Content-Type': 'application/octet-stream'},
          body: bytes,
        )
        .timeout(const Duration(minutes: 6));
    if (res.statusCode != 200) _fail('Upload call recording', res);
  }

  /// Sends a file (PDF, Word, PowerPoint, Excel or text) from the phone to the PC's documents folder.
  /// Sending the same file name again replaces it on the PC (the old copy is kept there as a version).
  Future<Map<String, dynamic>> uploadDocument(String fileName, Uint8List bytes) async {
    _needPc();
    final res = await http
        .post(
          Uri.parse('$_base/documents/upload').replace(queryParameters: {'name': fileName}),
          headers: {..._headers, 'Content-Type': 'application/octet-stream'},
          body: bytes,
        )
        .timeout(const Duration(minutes: 4));
    if (res.statusCode != 200) _fail('Send file to PC', res);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<List<Map<String, String>>> fetchKokoroVoices() async {
    if (isStandalone) return LocalEngine.kokoroVoices;
    final res = await http
        .get(Uri.parse('$_base/voices/kokoro'), headers: _headers)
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
          Uri.parse('$_base/calls/free-turn'),
          headers: _headers,
          body: jsonEncode({
            'call_sid': callSid,
            'caller_number': callerNumber,
            'speech': speech,
          }),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      _fail('Free call', res);
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<void> deleteMessage(int messageId) async {
    if (isStandalone) return local.deleteMessage(messageId);
    final res = await http
        .delete(Uri.parse('$_base/messages/$messageId'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) _fail('Delete message', res);
  }

  /// status: 'unread' | 'done' | 'replied' | 'archived'
  Future<void> setMessageStatus(int messageId, String status) async {
    if (isStandalone) return local.setMessageStatus(messageId, status);
    final res = await http
        .patch(
          Uri.parse('$_base/messages/$messageId'),
          headers: _headers,
          body: jsonEncode({'status': status}),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) _fail('Update message', res);
  }

  /// Applies [action] ('done' | 'unread' | 'archived' | 'delete') to many messages in one call.
  Future<void> bulkMessages(List<int> ids, String action) async {
    if (ids.isEmpty) return;
    if (isStandalone) return local.bulkMessages(ids, action);
    final res = await http
        .post(
          Uri.parse('$_base/messages/bulk'),
          headers: _headers,
          body: jsonEncode({'ids': ids, 'action': action}),
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) _fail('Update messages', res);
  }

  /// Ignores these senders: their existing messages are archived and new ones are
  /// not captured. Returns how many existing messages were archived.
  Future<int> ignoreSenders(List<({String name, String address})> senders) async {
    if (senders.isEmpty) return 0;
    if (isStandalone) return local.ignoreSenders(senders);
    final res = await http
        .post(
          Uri.parse('$_base/ignored-senders'),
          headers: _headers,
          body: jsonEncode({
            'senders': [
              for (final s in senders) {'sender_name': s.name, 'sender_address': s.address}
            ],
          }),
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) _fail('Ignore sender', res);
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['archived'] as num?)?.toInt() ?? 0;
  }

  Future<List<({String key, String label})>> fetchIgnoredSenders() async {
    List<dynamic> raw;
    if (isStandalone) {
      raw = await local.fetchIgnoredSenders();
    } else {
      final res = await http
          .get(Uri.parse('$_base/ignored-senders'), headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) _fail('Load ignored senders', res);
      raw = jsonDecode(res.body) as List<dynamic>;
    }
    return [
      for (final e in raw)
        if (e is Map) (key: (e['key'] ?? '').toString(), label: (e['label'] ?? e['key'] ?? '').toString())
    ];
  }

  Future<void> removeIgnoredSender(String key) async {
    if (isStandalone) return local.removeIgnoredSender(key);
    final res = await http
        .post(
          Uri.parse('$_base/ignored-senders/remove'),
          headers: _headers,
          body: jsonEncode({'key': key}),
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) _fail('Remove ignored sender', res);
  }

  Future<void> deleteAppointment(int appointmentId) async {
    // Drop the spoken alerts that were armed for it.
    await local.notifications.cancel(7000 + appointmentId);
    await local.notifications.cancel(7500 + appointmentId);
    if (isStandalone) return local.deleteAppointment(appointmentId);
    final res = await http
        .delete(Uri.parse('$_base/appointments/$appointmentId'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) _fail('Delete appointment', res);
  }

  Future<void> hangUpCall(String callSid) async {
    if (isStandalone) return local.hangUpCall(callSid);
    try {
      await http
          .post(
            Uri.parse('$_base/calls/$callSid/hangup'),
            headers: _headers,
            body: '{}',
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }
}
