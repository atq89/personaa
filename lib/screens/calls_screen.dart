import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/auto_sync_service.dart';
import '../services/device_bridge.dart';
import '../services/voice_assistant.dart';
import '../services/voice_service.dart';
import '../widgets/ui_kit.dart';
import 'call_archive_screen.dart';

class CallsScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge? device;
  final AutoSyncService? sync;

  const CallsScreen({super.key, required this.api, this.device, this.sync});

  @override
  State<CallsScreen> createState() => _CallsScreenState();
}

class _CallsScreenState extends State<CallsScreen> {
  List<CallLogEntry> _calls = [];
  final Map<String, String> _names = {};
  bool _loading = true;
  bool _screeningOn = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.api.fetchCalls();
      final screening = await widget.device?.isCallScreeningEnabled() ?? true;
      for (final c in list) {
        if (_names.containsKey(c.callerNumber)) continue;
        final n = await widget.device?.contactNameForNumber(c.callerNumber);
        if (n != null) _names[c.callerNumber] = n;
      }
      if (!mounted) return;
      setState(() {
        _calls = list;
        _screeningOn = screening;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = Ui.err(e);
        _loading = false;
      });
    }
  }

  String _statusLabel(CallLogEntry c) {
    final started = DateTime.tryParse(c.startedAt);
    final stale = started != null && DateTime.now().difference(started).inMinutes > 10;
    if (c.callSid.startsWith('screened_')) return AppI18n.t('Incoming call', 'مكالمة واردة');
    if (c.status == 'completed') return AppI18n.t('Completed', 'مكتملة');
    if (c.status == 'in_progress' && stale) return AppI18n.t('Ended', 'انتهت');
    return AppI18n.t('In progress', 'جارية');
  }

  Future<void> _sendCallbackMessage(String callerNumber) async {
    String owner = 'User';
    try {
      final prof = await widget.api.fetchProfile();
      owner = prof.name.trim().isEmpty ? 'User' : prof.name.trim();
    } catch (_) {}
    final msg =
        'مرحباً، معك المساعد الشخصي لـ $owner. $owner لم يتمكن من الرد على اتصالك الآن — كيف أقدر أساعدك؟ أرسل طلبك أو الوقت المناسب لك وسأنسق الموعد.\n\n'
        "Hi, this is $owner's Assistant. $owner missed your call — how can I help you? Reply with your request or preferred time and I'll schedule it.";
    if (widget.device == null || !mounted) return;
    final err = await VoiceAssistant.launchWithNumberFallback(
      context,
      device: widget.device!,
      channel: 'whatsapp',
      address: callerNumber,
      senderName: callerNumber,
      subject: 'Callback from $owner',
      body: msg,
    );
    if (mounted) {
      Ui.toast(
        context,
        err ?? AppI18n.t('Opened WhatsApp callback to $callerNumber', 'تم فتح واتساب للرد على $callerNumber'),
      );
    }
  }

  Future<void> _startFreeCall({String callerNumber = 'In-App Caller'}) async {
    final callSid = 'free_${DateTime.now().millisecondsSinceEpoch}';
    final speechCtrl = TextEditingController();
    final log = <String>[];
    bool busy = false;
    try {
      final first = await widget.api.freeCallTurn(
        callSid: callSid,
        callerNumber: callerNumber,
        speech: '',
      );
      log.add('${AppI18n.t('Assistant', 'المساعد')}: ${first['say']}');
      VoiceService.speak(
        (first['say'] ?? '').toString(),
        vault: widget.api.local.vault,
      );
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
      return;
    }
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> turn(String text) async {
            if (text.trim().isEmpty || busy) return;
            busy = true;
            log.add('${AppI18n.t('Caller', 'المتصل')}: $text');
            setLocal(() {});
            try {
              final res = await widget.api.freeCallTurn(
                callSid: callSid,
                callerNumber: callerNumber,
                speech: text,
              );
              log.add('${AppI18n.t('Assistant', 'المساعد')}: ${res['say']}');
              VoiceService.speak(
                (res['say'] ?? '').toString(),
                vault: widget.api.local.vault,
              );
            } catch (e) {
              log.add('⚠ ${Ui.err(e)}');
            } finally {
              busy = false;
              if (ctx.mounted) setLocal(() {});
            }
          }

          return AlertDialog(
            title: Text(AppI18n.t('AI call practice', 'مكالمة تجريبية بالذكاء الاصطناعي')),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: SingleChildScrollView(
                      reverse: true,
                      child: Text(log.join('\n\n')),
                    ),
                  ),
                  if (busy) const LinearProgressIndicator(),
                  const SizedBox(height: 12),
                  TextField(
                    controller: speechCtrl,
                    decoration: InputDecoration(
                      labelText: AppI18n.t('Caller says…', 'المتصل يقول…'),
                    ),
                    onSubmitted: (v) {
                      speechCtrl.clear();
                      turn(v);
                    },
                  ),
                ],
              ),
            ),
            actions: [
              if (widget.device != null)
                IconButton(
                  tooltip: AppI18n.t('Speak as caller', 'تحدث كمتصل'),
                  onPressed: busy
                      ? null
                      : () async {
                          final spoken = await widget.device!.listenVoiceCommand(
                            prompt: AppI18n.t('Speak as the caller…', 'تحدث كأنك المتصل…'),
                          );
                          await turn(spoken);
                        },
                  icon: const Icon(Icons.mic),
                ),
              TextButton(
                onPressed: () {
                  VoiceService.stop();
                  Navigator.pop(ctx);
                },
                child: Text(AppI18n.t('Hang up', 'إنهاء')),
              ),
              FilledButton(
                onPressed: busy
                    ? null
                    : () {
                        final text = speechCtrl.text;
                        speechCtrl.clear();
                        turn(text);
                      },
                child: Text(AppI18n.t('Say', 'قل')),
              ),
            ],
          );
        },
      ),
    );
    Future.delayed(const Duration(milliseconds: 400), speechCtrl.dispose);
    VoiceService.stop();
    await widget.api.hangUpCall(callSid);
    await widget.sync?.syncNow();
    await _load();
  }

  Widget _screeningBanner() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Card(
        color: cs.tertiaryContainer.withValues(alpha: 0.6),
        child: ListTile(
          leading: const Icon(Icons.shield_outlined),
          title: Text(AppI18n.t('Caller capture is off', 'التقاط المتصلين متوقف')),
          subtitle: Text(AppI18n.t(
            'Allow Personaa as the call-screening app so incoming callers are logged here.',
            'اسمح لبيرسونا كتطبيق فحص المكالمات ليتم تسجيل المتصلين هنا.',
          )),
          trailing: FilledButton(
            onPressed: () async {
              final ok = await widget.device?.requestCallScreeningRole() ?? false;
              if (mounted) {
                Ui.toast(context, ok ? AppI18n.t('Caller capture enabled', 'تم التفعيل') : AppI18n.t('Not enabled', 'لم يتم التفعيل'));
              }
              await _load();
            },
            child: Text(AppI18n.t('Enable', 'تفعيل')),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = ErrorState(message: _error!, onRetry: _load);
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            if (!_screeningOn && widget.device != null) _screeningBanner(),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => CallArchiveScreen(api: widget.api)),
                  ),
                  icon: const Icon(Icons.library_books_outlined, size: 18),
                  label: Text(AppI18n.t('Call archive (transcripts)', 'أرشيف المكالمات (النصوص)')),
                ),
              ),
            ),
            if (_calls.isEmpty)
              EmptyState(
                icon: Icons.call_outlined,
                title: AppI18n.t('No calls yet', 'لا توجد مكالمات بعد'),
                message: AppI18n.t(
                  'Screened callers and AI-answered calls appear here. Try a practice call below.',
                  'تظهر هنا المكالمات المفحوصة والتي رد عليها المساعد. جرّب مكالمة تجريبية.',
                ),
              ),
            for (final c in _calls)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    shape: const Border(),
                    leading: CircleAvatar(
                      backgroundColor: cs.primaryContainer,
                      child: Icon(Icons.phone_in_talk_outlined, color: cs.onPrimaryContainer),
                    ),
                    title: Text(_names[c.callerNumber] ?? c.callerNumber),
                    subtitle: Text('${Ui.friendlyTime(c.startedAt)} · ${_statusLabel(c)}'),
                    trailing: c.appointmentId != null
                        ? Pill(AppI18n.t('Booked', 'تم الحجز'), color: const Color(0xFF2E7D32), icon: Icons.event)
                        : null,
                    children: [
                      if (_names.containsKey(c.callerNumber))
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(c.callerNumber, style: TextStyle(color: cs.onSurfaceVariant)),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: SelectableText(
                            c.transcript.isEmpty
                                ? AppI18n.t('No transcript recorded.', 'لا يوجد نص مسجل.')
                                : c.transcript,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            FilledButton.tonalIcon(
                              icon: const Icon(Icons.chat, size: 18),
                              label: Text(AppI18n.t('WhatsApp callback', 'رد عبر واتساب')),
                              onPressed: () => _sendCallbackMessage(c.callerNumber),
                            ),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.record_voice_over, size: 18),
                              label: Text(AppI18n.t('AI voice reply', 'رد صوتي ذكي')),
                              onPressed: () => _startFreeCall(callerNumber: c.callerNumber),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'calls_fab',
        onPressed: _startFreeCall,
        icon: const Icon(Icons.call),
        label: Text(AppI18n.t('Practice call', 'مكالمة تجريبية')),
      ),
    );
  }
}
