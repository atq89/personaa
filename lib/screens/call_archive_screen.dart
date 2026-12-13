import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/call_archive_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/call_recording_sync.dart';
import '../widgets/ui_kit.dart';

String _sourceLabel(String s) => switch (s) {
      'twilio' => AppI18n.t('Answered by Personaa', 'رد عليها بيرسونا'),
      'phone_recording' => AppI18n.t('Phone recording', 'تسجيل الهاتف'),
      'mic' => AppI18n.t('Microphone recording', 'تسجيل بالميكروفون'),
      'voice_note' => AppI18n.t('WhatsApp voice message', 'رسالة صوتية واتساب'),
      _ => s,
    };

IconData _sourceIcon(String s) => switch (s) {
      'twilio' => Icons.support_agent_outlined,
      'phone_recording' => Icons.phone_in_talk_outlined,
      'voice_note' => Icons.graphic_eq,
      _ => Icons.mic_none_outlined,
    };

String _statusLabel(CallArchiveItem i) => switch (i.status) {
      'queued' => AppI18n.t('Waiting…', 'في الانتظار…'),
      'transcribing' => AppI18n.t('Writing the transcript…', 'جارٍ كتابة النص…'),
      'analyzing' => AppI18n.t('Summarizing…', 'جارٍ التلخيص…'),
      'error' => AppI18n.t('Failed', 'فشل'),
      _ => '',
    };

String _duration(int s) {
  if (s <= 0) return '';
  final m = s ~/ 60;
  return m > 0 ? '$m min' : '$s s';
}

class CallArchiveScreen extends StatefulWidget {
  const CallArchiveScreen({super.key, required this.api});
  final ApiClient api;

  @override
  State<CallArchiveScreen> createState() => _CallArchiveScreenState();
}

class _CallArchiveScreenState extends State<CallArchiveScreen> {
  List<CallArchiveItem> _items = [];
  final _search = TextEditingController();
  bool _loading = true;
  String? _error;
  Timer? _timer;
  bool _recording = false;
  int _recSec = 0;
  int _pending = 0;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _tick() async {
    if (!mounted) return;
    if (_recording) {
      final info = await CallRecordingSync.info();
      if (mounted) setState(() => _recSec = (info['recSeconds'] as num?)?.toInt() ?? _recSec);
    } else if (_items.any((i) => i.busy)) {
      await _load(quiet: true);
    }
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final items = await widget.api.fetchCallArchive(q: _search.text);
      final info = await CallRecordingSync.info();
      final pending = await CallRecordingSync.pendingMicCount();
      if (!mounted) return;
      setState(() {
        _items = items;
        _recording = info['recording'] == true;
        _pending = pending;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _toggleRecord() async {
    if (_recording) {
      final secs = await CallRecordingSync.stopRecording(widget.api);
      if (!mounted) return;
      setState(() => _recording = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(secs == null
            ? AppI18n.t('Nothing was recorded.', 'لم يتم تسجيل شيء.')
            : AppI18n.t('Saved ${secs}s. It will be transcribed on your PC.', 'تم حفظ $secs ثانية. سيتم نسخها على الكمبيوتر.')),
      ));
      await _load();
      return;
    }
    final st = await Permission.microphone.request();
    if (!st.isGranted) return;
    final ok = await CallRecordingSync.startRecording();
    if (!mounted) return;
    setState(() {
      _recording = ok;
      _recSec = 0;
    });
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AppI18n.t('Could not start the recording (is the microphone in use?).', 'تعذر بدء التسجيل (هل الميكروفون مستخدم؟).')),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(AppI18n.t('Call archive', 'أرشيف المكالمات')),
        actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      floatingActionButton: widget.api.isStandalone || !CallRecordingSync.available
          ? null
          : FloatingActionButton.extended(
              onPressed: _toggleRecord,
              backgroundColor: _recording ? const Color(0xFFC62828) : null,
              foregroundColor: _recording ? Colors.white : null,
              icon: Icon(_recording ? Icons.stop : Icons.mic),
              label: Text(_recording
                  ? AppI18n.t('Stop · ${_recSec ~/ 60}:${(_recSec % 60).toString().padLeft(2, '0')}', 'إيقاف · ${_recSec ~/ 60}:${(_recSec % 60).toString().padLeft(2, '0')}')
                  : AppI18n.t('Record', 'تسجيل')),
            ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _load(),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: AppI18n.t('Search names, words, summaries (Arabic or English)', 'ابحث في الأسماء والكلمات والملخصات (عربي أو إنجليزي)'),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _search.clear();
                          _load();
                        },
                      ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (_pending > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                AppI18n.t('$_pending recording(s) waiting for Wi-Fi to upload.', '$_pending تسجيل بانتظار الواي فاي للرفع.'),
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? ErrorState(message: _error!, onRetry: _load)
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: _items.isEmpty
                            ? ListView(children: [
                                EmptyState(
                                  icon: Icons.library_books_outlined,
                                  title: AppI18n.t('No calls archived yet', 'لا توجد مكالمات مؤرشفة بعد'),
                                  message: AppI18n.t(
                                    'Turn on "Call transcripts" in Settings. New calls then appear here with a summary and suggested actions.',
                                    'فعّل "نسخ المكالمات" من الإعدادات. ستظهر المكالمات الجديدة هنا مع ملخص واقتراحات.',
                                  ),
                                ),
                              ])
                            : ListView.builder(
                                padding: const EdgeInsets.only(bottom: 96),
                                itemCount: _items.length,
                                itemBuilder: (ctx, i) => _tile(_items[i], cs),
                              ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _tile(CallArchiveItem it, ColorScheme cs) {
    final sub = [
      Ui.friendlyTime(it.startedAt),
      _duration(it.durationS),
      _sourceLabel(it.source),
    ].where((e) => e.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: CircleAvatar(
            backgroundColor: cs.primaryContainer,
            child: it.busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(_sourceIcon(it.source), color: cs.onPrimaryContainer),
          ),
          title: Text(it.who.isEmpty ? AppI18n.t('Unknown caller', 'متصل غير معروف') : it.who),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(sub, style: const TextStyle(fontSize: 12)),
              if (it.busy || it.status == 'error')
                Text(_statusLabel(it), style: TextStyle(color: it.status == 'error' ? const Color(0xFFC62828) : cs.primary, fontSize: 12))
              else if (it.preview.isNotEmpty)
                Text(it.preview, maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
          ),
          trailing: it.newSuggestions > 0
              ? Pill('${it.newSuggestions} ${AppI18n.t('to add', 'للإضافة')}', color: cs.primary, icon: Icons.add_task)
              : null,
          onTap: () async {
            await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CallDetailScreen(api: widget.api, id: it.id)));
            if (mounted) _load(quiet: true);
          },
        ),
      ),
    );
  }
}

class CallDetailScreen extends StatefulWidget {
  const CallDetailScreen({super.key, required this.api, required this.id});
  final ApiClient api;
  final String id;

  @override
  State<CallDetailScreen> createState() => _CallDetailScreenState();
}

class _CallDetailScreenState extends State<CallDetailScreen> {
  CallArchiveRecord? _rec;
  String? _error;
  String _lang = AppI18n.isAr ? 'ar' : 'en';
  Timer? _timer;
  final Set<String> _working = {};

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      final r = _rec;
      if (r != null && (r.head.busy || r.translating.isNotEmpty)) _load();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await widget.api.fetchCallRecord(widget.id);
      if (!mounted) return;
      setState(() {
        _rec = r;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _apply(CallSuggestion s, {bool dismiss = false}) async {
    setState(() => _working.add(s.id));
    try {
      await widget.api.applyCallSuggestion(widget.id, s.id, dismiss: dismiss);
      if (!dismiss && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(switch (s.type) {
            'goal' => AppI18n.t('Added to your goals.', 'تمت الإضافة إلى أهدافك.'),
            'reminder' => AppI18n.t('Reminder added.', 'تمت إضافة التذكير.'),
            _ => AppI18n.t('Added to your calendar.', 'تمت الإضافة إلى التقويم.'),
          }),
        ));
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))));
      }
    } finally {
      if (mounted) setState(() => _working.remove(s.id));
    }
  }

  Future<void> _translate(String to) async {
    try {
      await widget.api.requestCallTranslation(widget.id, to);
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppI18n.t('Delete this call?', 'حذف هذه المكالمة؟')),
        content: Text(AppI18n.t('The transcript and summary will be removed from your PC.', 'سيتم حذف النص والملخص من الكمبيوتر.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(AppI18n.t('Cancel', 'إلغاء'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(AppI18n.t('Delete', 'حذف'))),
        ],
      ),
    );
    if (ok != true) return;
    await widget.api.deleteCallRecord(widget.id);
    if (mounted) Navigator.pop(context);
  }

  IconData _typeIcon(String t) => switch (t) {
        'appointment' => Icons.event_outlined,
        'goal' => Icons.flag_outlined,
        'reminder' => Icons.alarm_outlined,
        _ => Icons.check_circle_outline,
      };

  String _typeLabel(String t) => switch (t) {
        'appointment' => AppI18n.t('Calendar', 'التقويم'),
        'goal' => AppI18n.t('Goal', 'هدف'),
        'reminder' => AppI18n.t('Reminder', 'تذكير'),
        _ => AppI18n.t('To do', 'مهمة'),
      };

  @override
  Widget build(BuildContext context) {
    final r = _rec;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(r == null ? AppI18n.t('Call', 'مكالمة') : (r.head.who.isEmpty ? AppI18n.t('Call', 'مكالمة') : r.head.who)),
        actions: [
          if (r != null && r.text.isNotEmpty)
            IconButton(
              tooltip: AppI18n.t('Copy transcript', 'نسخ النص'),
              icon: const Icon(Icons.copy_outlined),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _shownTranscript(r)));
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppI18n.t('Copied.', 'تم النسخ.'))));
              },
            ),
          if (r != null) IconButton(tooltip: AppI18n.t('Delete', 'حذف'), icon: const Icon(Icons.delete_outline), onPressed: _delete),
        ],
      ),
      body: r == null
          ? (_error != null ? ErrorState(message: _error!, onRetry: _load) : const Center(child: CircularProgressIndicator()))
          : ListView(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 40),
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Pill(_sourceLabel(r.head.source), color: cs.primary, icon: _sourceIcon(r.head.source)),
                    Pill(Ui.friendlyTime(r.head.startedAt), color: cs.secondary, icon: Icons.schedule),
                    if (r.head.durationS > 0) Pill(_duration(r.head.durationS), color: cs.secondary, icon: Icons.timer_outlined),
                    if (r.head.language.isNotEmpty)
                      Pill(r.mixed ? 'العربية + English' : (r.head.language == 'ar' ? 'العربية' : 'English'), color: cs.tertiary, icon: Icons.translate),
                  ],
                ),
                if (r.head.busy)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Row(children: [
                      const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                      const SizedBox(width: 12),
                      Text(_statusLabel(r.head)),
                    ]),
                  ),
                if (r.head.status == 'error')
                  Card(
                    color: const Color(0xFFFFEBEE),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(r.head.error, style: const TextStyle(color: Color(0xFFB71C1C))),
                        const SizedBox(height: 8),
                        OutlinedButton(
                          onPressed: () async {
                            await widget.api.retryCallRecord(widget.id);
                            await _load();
                          },
                          child: Text(AppI18n.t('Retry', 'إعادة المحاولة')),
                        ),
                      ]),
                    ),
                  ),
                if (r.head.status == 'done') ...[
                  const SizedBox(height: 10),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'en', label: Text('English')),
                      ButtonSegment(value: 'ar', label: Text('العربية')),
                    ],
                    selected: {_lang},
                    onSelectionChanged: (v) => setState(() => _lang = v.first),
                  ),
                  SectionTitle(AppI18n.t('Summary', 'الملخص')),
                  SelectableText(
                    (_lang == 'ar' ? r.summaryAr : r.summaryEn).isEmpty ? '—' : (_lang == 'ar' ? r.summaryAr : r.summaryEn),
                    textDirection: _lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
                    style: const TextStyle(fontSize: 15, height: 1.4),
                  ),
                  if (r.keyPoints.isNotEmpty) ...[
                    SectionTitle(AppI18n.t('Key points', 'أهم النقاط')),
                    for (final k in r.keyPoints)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('• '),
                          Expanded(child: SelectableText(k)),
                        ]),
                      ),
                  ],
                  if (r.suggestions.isNotEmpty) ...[
                    SectionTitle(AppI18n.t('Suggested actions', 'إجراءات مقترحة')),
                    for (final s in r.suggestions) _suggestion(s, cs),
                  ],
                  SectionTitle(AppI18n.t('Transcript', 'النص الكامل')),
                  _transcript(r, cs),
                ],
              ],
            ),
    );
  }

  Widget _suggestion(CallSuggestion s, ColorScheme cs) {
    final working = _working.contains(s.id);
    final done = s.status != 'new';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(
          children: [
            Icon(_typeIcon(s.type), color: done ? cs.outline : cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.title, style: TextStyle(fontWeight: FontWeight.w600, decoration: s.status == 'dismissed' ? TextDecoration.lineThrough : null)),
                  Text(
                    [_typeLabel(s.type), '${s.date} ${s.time}'.trim(), s.person].where((e) => e.isNotEmpty).join(' · '),
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (s.status == 'added')
              Pill(AppI18n.t('Added', 'تمت الإضافة'), color: const Color(0xFF2E7D32), icon: Icons.check)
            else if (s.status == 'dismissed')
              Pill(AppI18n.t('Skipped', 'تم التخطي'), color: cs.outline)
            else if (working)
              const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
            else ...[
              IconButton(tooltip: AppI18n.t('Skip', 'تخطي'), icon: const Icon(Icons.close), onPressed: () => _apply(s, dismiss: true)),
              FilledButton(onPressed: () => _apply(s), child: Text(AppI18n.t('Add', 'إضافة'))),
            ],
          ],
        ),
      ),
    );
  }

  String _shownTranscript(CallArchiveRecord r) {
    if (r.head.language == _lang || r.head.language.isEmpty) return r.text;
    return r.translations[_lang] ?? r.text;
  }

  Widget _transcript(CallArchiveRecord r, ColorScheme cs) {
    if (r.text.isEmpty) {
      return Text(AppI18n.t('No speech was recognised.', 'لم يتم التعرف على كلام.'));
    }
    final needsTranslation = r.head.language.isNotEmpty && r.head.language != _lang;
    final translated = r.translations[_lang];
    final translating = r.translating.contains(_lang);
    final textOut = needsTranslation ? (translated ?? '') : r.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (needsTranslation && translated == null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: translating
                ? Row(children: [
                    const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 10),
                    Text(AppI18n.t('Translating…', 'جارٍ الترجمة…')),
                  ])
                : OutlinedButton.icon(
                    onPressed: () => _translate(_lang),
                    icon: const Icon(Icons.translate),
                    label: Text(_lang == 'ar' ? 'ترجمة النص إلى العربية' : 'Translate transcript to English'),
                  ),
          ),
        if (textOut.isNotEmpty)
          SelectableText(
            textOut,
            textDirection: (needsTranslation ? _lang : r.head.language) == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            style: const TextStyle(height: 1.5),
          ),
        if (needsTranslation && translated != null)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(AppI18n.t('Original', 'النص الأصلي'), style: const TextStyle(fontSize: 13)),
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: SelectableText(r.text, textDirection: r.head.language == 'ar' ? TextDirection.rtl : TextDirection.ltr),
              ),
            ],
          ),
        if (r.model.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('${AppI18n.t('Speech model', 'نموذج الكلام')}: ${r.model}', style: TextStyle(fontSize: 11, color: cs.outline)),
          ),
      ],
    );
  }
}
