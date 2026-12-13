// Models for the call archive (transcripts, summaries and suggested actions kept on the PC).

String _str(dynamic v, [String d = '']) => v == null ? d : v.toString();
int _int(dynamic v, [int d = 0]) => v is num ? v.toInt() : int.tryParse(_str(v)) ?? d;
bool _bool(dynamic v, [bool d = false]) => v is bool ? v : (v == null ? d : _str(v) == '1' || _str(v) == 'true');

class CallSuggestion {
  final String id;
  final String type; // appointment | task | reminder | goal
  final String title;
  final String date;
  final String time;
  final String person;
  final String note;
  final String status; // new | added | dismissed

  const CallSuggestion({
    required this.id,
    required this.type,
    required this.title,
    required this.date,
    required this.time,
    required this.person,
    required this.note,
    required this.status,
  });

  factory CallSuggestion.fromJson(Map<String, dynamic> j) => CallSuggestion(
        id: _str(j['id']),
        type: _str(j['type'], 'task'),
        title: _str(j['title']),
        date: _str(j['date']),
        time: _str(j['time']),
        person: _str(j['person']),
        note: _str(j['note']),
        status: _str(j['status'], 'new'),
      );

  /// "2026-12-17 10:30", "2026-12-17" or "" for display.
  String get whenText => [date, time].where((e) => e.isNotEmpty).join(' ');
}

class CallArchiveItem {
  final String id;
  final String source; // twilio | phone_recording | mic | voice_note
  final String startedAt;
  final int durationS;
  final String callerName;
  final String callerNumber;
  final String language;
  final String status; // queued | transcribing | analyzing | done | error
  final String error;
  final String preview;
  final int newSuggestions;

  const CallArchiveItem({
    required this.id,
    required this.source,
    required this.startedAt,
    required this.durationS,
    required this.callerName,
    required this.callerNumber,
    required this.language,
    required this.status,
    required this.error,
    required this.preview,
    required this.newSuggestions,
  });

  factory CallArchiveItem.fromJson(Map<String, dynamic> j) => CallArchiveItem(
        id: _str(j['id']),
        source: _str(j['source']),
        startedAt: _str(j['started_at']),
        durationS: _int(j['duration_s']),
        callerName: _str(j['caller_name']),
        callerNumber: _str(j['caller_number']),
        language: _str(j['language']),
        status: _str(j['status']),
        error: _str(j['error']),
        preview: _str(j['preview']),
        newSuggestions: _int(j['new_suggestions']),
      );

  bool get busy => status == 'queued' || status == 'transcribing' || status == 'analyzing';
  String get who => callerName.isNotEmpty ? callerName : callerNumber;
}

class CallArchiveRecord {
  final CallArchiveItem head;
  final String text;
  final String summaryEn;
  final String summaryAr;
  final List<String> keyPoints;
  final List<CallSuggestion> suggestions;
  final Map<String, String> translations;
  final List<String> translating;
  final bool mixed;
  final String model;

  const CallArchiveRecord({
    required this.head,
    required this.text,
    required this.summaryEn,
    required this.summaryAr,
    required this.keyPoints,
    required this.suggestions,
    required this.translations,
    required this.translating,
    required this.mixed,
    required this.model,
  });

  factory CallArchiveRecord.fromJson(Map<String, dynamic> j) {
    final summary = j['summary'] is Map ? Map<String, dynamic>.from(j['summary'] as Map) : <String, dynamic>{};
    final tr = j['translations'] is Map ? Map<String, dynamic>.from(j['translations'] as Map) : <String, dynamic>{};
    return CallArchiveRecord(
      head: CallArchiveItem.fromJson(j),
      text: _str(j['text']),
      summaryEn: _str(summary['en']),
      summaryAr: _str(summary['ar']),
      keyPoints: [for (final k in (j['key_points'] as List? ?? const [])) _str(k)],
      suggestions: [
        for (final s in (j['suggestions'] as List? ?? const []))
          if (s is Map) CallSuggestion.fromJson(Map<String, dynamic>.from(s)),
      ],
      translations: {for (final e in tr.entries) e.key: _str(e.value)},
      translating: [for (final t in (j['translating'] as List? ?? const [])) _str(t)],
      mixed: _bool(j['mixed']),
      model: _str(j['model']),
    );
  }
}

class CallArchiveSettings {
  final bool enabled;
  final bool twilio;
  final bool phoneRecordings;
  final bool mic;
  final bool voiceNotes;
  final bool wifiOnly;
  final bool suggest;
  final int retentionDays;
  // engine
  final bool engineInstalled;
  final String engineModel;
  final String engineDevice;
  final bool denoise;

  const CallArchiveSettings({
    this.enabled = false,
    this.twilio = true,
    this.phoneRecordings = true,
    this.mic = true,
    this.voiceNotes = true,
    this.wifiOnly = true,
    this.suggest = true,
    this.retentionDays = 0,
    this.engineInstalled = false,
    this.engineModel = '',
    this.engineDevice = '',
    this.denoise = false,
  });

  factory CallArchiveSettings.fromJson(Map<String, dynamic> j) {
    final s = j['settings'] is Map ? Map<String, dynamic>.from(j['settings'] as Map) : <String, dynamic>{};
    final e = j['engine'] is Map ? Map<String, dynamic>.from(j['engine'] as Map) : <String, dynamic>{};
    return CallArchiveSettings(
      enabled: _bool(s['enabled']),
      twilio: _bool(s['twilio'], true),
      phoneRecordings: _bool(s['phone_recordings'], true),
      mic: _bool(s['mic'], true),
      voiceNotes: _bool(s['voice_notes'], true),
      wifiOnly: _bool(s['wifi_only'], true),
      suggest: _bool(s['suggest'], true),
      retentionDays: _int(s['retention_days']),
      engineInstalled: _bool(e['installed']),
      engineModel: _str(e['model']),
      engineDevice: _str(e['device']),
      denoise: _bool(e['denoise']),
    );
  }
}

/// What the phone's own call recorder (Samsung, Xiaomi...) names its files; used to find who the call was with.
class RecordingNameParser {
  /// "Call recording Sara_241212_101010.m4a", "Sara(+966500000001)_20241212101010.mp3" -> (name, number).
  static ({String name, String number}) parse(String fileName) {
    var base = fileName.replaceAll(RegExp(r'\.[A-Za-z0-9]{2,4}$'), '');
    base = base.replaceAll(RegExp(r'^(call recording|call_recording|call|recording|مكالمة|تسجيل مكالمة)[\s_-]*', caseSensitive: false), '');
    base = base.replaceAll(RegExp(r'[_\s-]*\d{6,14}([_\s-]\d{4,6})?$'), '').trim();
    final number = RegExp(r'\+?\d[\d\s-]{6,16}\d').firstMatch(base)?.group(0)?.replaceAll(RegExp(r'[\s-]'), '') ?? '';
    var name = base.replaceAll(RegExp(r'[\(\[]?\+?\d[\d\s-]{6,16}\d[\)\]]?'), '').replaceAll(RegExp(r'[_]+'), ' ').trim();
    if (RegExp(r'^\d+$').hasMatch(name)) name = '';
    return (name: name, number: number);
  }
}
