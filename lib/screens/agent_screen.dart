import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../services/agent_prompts.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/device_bridge.dart';
import '../services/voice_assistant.dart';
import '../services/voice_service.dart';
import '../widgets/file_chip.dart';
import '../widgets/prompt_buttons.dart';
import '../widgets/ui_kit.dart';

class AgentScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge? device;

  const AgentScreen({super.key, required this.api, this.device});

  /// A file that arrived through "Share > Personaa" (or was sent from elsewhere in the app): shows in the conversation with an Open button.
  static void noteSharedFile(Map<String, dynamic> r) {
    final file = AgentFile('${r['id']}', '${r['file']}', '${r['kind']}', '${r['version']}');
    final replaced = r['replaced'] == true;
    _AgentScreenState._history.add({'role': 'user', 'text': '📎 ${file.name}.${file.kind}'});
    _AgentScreenState._history.add({
      'role': 'assistant',
      'text': AppI18n.t(
        replaced
            ? 'Replaced “${file.name}” on the PC (now version ${file.version}; the old copy is kept). Ask me to summarize it, answer a question about it, or change something in it.'
            : 'Sent “${file.name}” to the PC. Ask me to summarize it, answer a question about it, or change something in it.',
        replaced
            ? 'استبدلت «${file.name}» على الكمبيوتر (النسخة ${file.version}، والقديمة محفوظة). اطلب مني تلخيصه أو الإجابة عن سؤال فيه أو تعديل شيء فيه.'
            : 'أرسلت «${file.name}» إلى الكمبيوتر. اطلب مني تلخيصه أو الإجابة عن سؤال فيه أو تعديل شيء فيه.',
      ),
      'file': file.encode(),
    });
  }

  static void noteSharedFileFailed(String name, Object error) {
    _AgentScreenState._history.add({'role': 'user', 'text': '📎 $name'});
    _AgentScreenState._history.add({
      'role': 'assistant',
      'text': AppI18n.t('Could not send “$name” to the PC: ${Ui.err(error)}', 'تعذر إرسال «$name» إلى الكمبيوتر: ${Ui.err(error)}'),
    });
  }

  @override
  State<AgentScreen> createState() => _AgentScreenState();
}

class _AgentScreenState extends State<AgentScreen> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scroll = ScrollController();
  // Kept at class level so the conversation survives switching tabs.
  static final List<Map<String, String>> _history = [];
  static GoalDraftSession? _goalSession;
  bool _sending = false;
  bool _voiceOn = true;

  @override
  void initState() {
    super.initState();
    VoiceService.isEnabled().then((v) {
      if (mounted) setState(() => _voiceOn = v);
    });
  }

  @override
  void dispose() {
    VoiceService.stop();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  static List<String> _quickPrompts() => AppI18n.isAr
      ? const [
          'أضف هدف جديد',
          'الملخص اليومي',
          'لخص الرسائل الحرجة والتي تحتاج إجراء',
          'لخص جميع المكالمات',
          'ما هي مواعيدي اليوم؟',
          'افتح واتساب',
          'مضامير مشي قريبة مني',
          'ما حالة الطقس اليوم؟',
          'ما هي أوقات الصلاة اليوم؟',
          'أقرب صيدلية مفتوحة',
          'اعمل لي عرض بوربوينت عن الأمن السيبراني',
        ]
      : const [
          'Set a new goal',
          'Daily briefing',
          'Summarize critical & action needed messages',
          'Summarize all my calls',
          'What appointments do I have today?',
          'Open WhatsApp',
          'Walking & running tracks near me',
          'What is the weather today?',
          'What are today\'s prayer times?',
          'Nearest open pharmacy',
          'Make me a PowerPoint on cybersecurity basics',
        ];

  Future<String?> _tryLocalDeviceCommand(String trimmed) {
    return VoiceAssistant.tryHandleCommand(
      context,
      command: trimmed,
      api: widget.api,
      device: widget.device,
    );
  }

  Future<void> _listenVoiceCommand() async {
    if (widget.device == null || _sending) return;
    final spoken = await widget.device!.listenVoiceCommand(
      prompt: AppI18n.t('Ask Personaa or say a command…', 'اسأل بيرسونا أو قل أمراً…'),
    );
    if (spoken.isNotEmpty) {
      await _send(spoken);
    }
  }

  Future<void> _send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _sending) return;
    _controller.clear();
    setState(() {
      _history.add({'role': 'user', 'text': trimmed});
      _sending = true;
    });
    _scrollToEnd();
    try {
      // 1. Active step-by-step goal conversation turn
      if (_goalSession != null) {
        final nextPrompt = _goalSession!.advance(trimmed);
        if (_goalSession!.cancelled) {
          _goalSession = null;
          final msg = nextPrompt ?? AppI18n.t('Cancelled.', 'تم الإلغاء.');
          if (!mounted) return;
          setState(() {
            _history.add({'role': 'assistant', 'text': msg});
            _sending = false;
          });
          if (_voiceOn) VoiceService.speak(msg, vault: widget.api.local.vault, force: true);
          return;
        }
        if (_goalSession!.finished) {
          final draft = _goalSession!;
          _goalSession = null;
          final created = await widget.api.createGoal(
            title: draft.title,
            category: draft.category,
            targetDate: draft.targetDate,
            reminderHhmm: draft.reminderHhmm,
            priority: draft.priority,
            horizon: draft.horizon,
          );
          final doneMsg = AppI18n.t(
            'Added your ${created.horizon} ${created.priority} goal "${created.title}" '
                '(${created.category}, reminder at ${created.reminderHhmm}).\n\n'
                'First tip: ${created.lastTip}',
            'تمت إضافة هدفك "${created.title}" مع تذكير الساعة ${created.reminderHhmm}.\n\n'
                'أول نصيحة: ${created.lastTip}',
          );
          if (!mounted) return;
          setState(() {
            _history.add({'role': 'assistant', 'text': doneMsg});
            _sending = false;
          });
          if (_voiceOn) VoiceService.speak(doneMsg, vault: widget.api.local.vault, force: true);
          return;
        }
        final promptText = nextPrompt ?? _goalSession!.currentPrompt;
        if (!mounted) return;
        setState(() {
          _history.add({'role': 'assistant', 'text': promptText});
          _sending = false;
        });
        if (_voiceOn) VoiceService.speak(promptText, vault: widget.api.local.vault, force: true);
        return;
      }

      // 2. Start a new interactive goal conversation if requested
      if (GoalDraftSession.isGoalTrigger(trimmed)) {
        _goalSession = GoalDraftSession.startFrom(trimmed);
        final promptText = _goalSession!.currentPrompt;
        if (!mounted) return;
        setState(() {
          _history.add({'role': 'assistant', 'text': promptText});
          _sending = false;
        });
        if (_voiceOn) VoiceService.speak(promptText, vault: widget.api.local.vault, force: true);
        return;
      }

      final localReply = await _tryLocalDeviceCommand(trimmed);
      if (localReply != null) {
        if (!mounted) return;
        setState(() {
          _history.add({'role': 'assistant', 'text': localReply});
          _sending = false;
        });
        if (_voiceOn) {
          VoiceService.speak(localReply, vault: widget.api.local.vault, force: true);
        }
        return;
      }
      final coords = await widget.device?.getCurrentCoordinates();
      // The last turns (without the question just asked) let the assistant follow a conversation.
      final prior = _history.length > 1
          ? _history.sublist(_history.length > 9 ? _history.length - 9 : 0, _history.length - 1)
          : const <Map<String, String>>[];
      final rawReply = await widget.api.askAgent(
        trimmed,
        lat: coords?.lat,
        lon: coords?.lon,
        device: widget.device,
        history: prior,
      );
      final parsed = AgentPrompt.split(rawReply);
      final reply = parsed.text;
      final madeFile = AgentFile.find(rawReply);
      if (!mounted) return;
      setState(() {
        _history.add({
          'role': 'assistant',
          'text': reply,
          if (parsed.prompts.isNotEmpty) 'prompts': AgentPrompt.encodeList(parsed.prompts),
          if (madeFile != null) 'file': madeFile.encode(),
        });
        _sending = false;
      });
      if (_voiceOn) {
        VoiceService.speak(reply, vault: widget.api.local.vault, force: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _history.add({
          'role': 'assistant',
          'text': AppI18n.t('Sorry, something went wrong: ${Ui.err(e)}', 'عذراً، حدث خطأ: ${Ui.err(e)}'),
        });
        _sending = false;
      });
    } finally {
      _scrollToEnd();
    }
  }

  /// Phone -> PC: picks a PDF / Word / PowerPoint / Excel / text file and sends it to the PC's documents folder.
  /// Afterwards "summarize it", questions about it, or "change ... in it" work on that file.
  Future<void> _attachFile() async {
    if (_sending) return;
    if (widget.api.isStandalone) {
      Ui.toast(context, AppI18n.t('Sending files needs the PC server. Connect it in Settings first.', 'إرسال الملفات يحتاج خادم الكمبيوتر. اربطه من الإعدادات أولاً.'));
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'docx', 'pptx', 'xlsx', 'txt', 'md', 'csv', 'jpg', 'jpeg', 'png', 'webp'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    final bytes = picked.bytes ?? (picked.path != null ? await File(picked.path!).readAsBytes() : null);
    if (bytes == null || !mounted) return;
    setState(() {
      _history.add({'role': 'user', 'text': '📎 ${picked.name}'});
      _sending = true;
    });
    _scrollToEnd();
    try {
      final r = await widget.api.uploadDocument(picked.name, bytes);
      final file = AgentFile('${r['id']}', '${r['file']}', '${r['kind']}', '${r['version']}');
      final replaced = r['replaced'] == true;
      if (!mounted) return;
      setState(() {
        _history.add({
          'role': 'assistant',
          'text': AppI18n.t(
            replaced
                ? 'Replaced “${file.name}” on the PC (now version ${file.version}; the old copy is kept). Ask me to summarize it, answer a question about it, or change something in it.'
                : 'Sent “${file.name}” to the PC. Ask me to summarize it, answer a question about it, or change something in it.',
            replaced
                ? 'استبدلت «${file.name}» على الكمبيوتر (النسخة ${file.version}، والقديمة محفوظة). اطلب مني تلخيصه أو الإجابة عن سؤال فيه أو تعديل شيء فيه.'
                : 'أرسلت «${file.name}» إلى الكمبيوتر. اطلب مني تلخيصه أو الإجابة عن سؤال فيه أو تعديل شيء فيه.',
          ),
          'file': file.encode(),
        });
        _sending = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _history.add({
          'role': 'assistant',
          'text': AppI18n.t('Could not send the file: ${Ui.err(e)}', 'تعذر إرسال الملف: ${Ui.err(e)}'),
        });
        _sending = false;
      });
    } finally {
      _scrollToEnd();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final chips = _goalSession != null ? _goalSession!.quickOptions : _quickPrompts();
    return Column(
      children: [
        Expanded(
          child: _history.isEmpty
              ? ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    EmptyState(
                      icon: Icons.auto_awesome,
                      title: AppI18n.t('How can I help?', 'كيف أقدر أساعدك؟'),
                      message: AppI18n.t(
                        'Ask about your messages, calls, calendar and goals — or the date, weather, places, directions and the web. I can also write the prompt for Claude or Gemini to build a PowerPoint, PDF, Excel or Word file.',
                        'اسأل عن رسائلك ومكالماتك وتقويمك وأهدافك — أو التاريخ والطقس والأماكن والاتجاهات والإنترنت. وأكتب لك أيضاً البرومبت لـ Claude أو Gemini لإنشاء عرض PowerPoint أو PDF أو Excel أو Word.',
                      ),
                    ),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final label in chips)
                          ActionChip(label: Text(label), onPressed: () => _send(label)),
                      ],
                    ),
                  ],
                )
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                  itemCount: _history.length,
                  itemBuilder: (ctx, i) {
                    final item = _history[i];
                    final isUser = item['role'] == 'user';
                    return Align(
                      alignment: isUser ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.82),
                        decoration: BoxDecoration(
                          color: isUser ? cs.primary : cs.surfaceContainerHighest,
                          borderRadius: BorderRadiusDirectional.only(
                            topStart: const Radius.circular(18),
                            topEnd: const Radius.circular(18),
                            bottomStart: Radius.circular(isUser ? 18 : 4),
                            bottomEnd: Radius.circular(isUser ? 4 : 18),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(
                              item['text'] ?? '',
                              style: TextStyle(color: isUser ? cs.onPrimary : cs.onSurface),
                            ),
                            if (!isUser) FileChip(AgentFile.decode(item['file']), api: widget.api),
                            if (!isUser) PromptButtons(AgentPrompt.decodeList(item['prompts'])),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (_history.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              itemCount: chips.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) => ActionChip(
                label: Text(chips[i]),
                onPressed: _sending ? null : () => _send(chips[i]),
              ),
            ),
          ),
        if (_sending) const LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          child: Row(
            children: [
              IconButton(
                tooltip: _voiceOn ? AppI18n.t('Mute voice', 'كتم الصوت') : AppI18n.t('Unmute voice', 'تشغيل الصوت'),
                onPressed: () async {
                  final next = !_voiceOn;
                  await VoiceService.setEnabled(next);
                  if (mounted) setState(() => _voiceOn = next);
                },
                icon: Icon(_voiceOn ? Icons.volume_up_outlined : Icons.volume_off_outlined),
              ),
              IconButton(
                tooltip: AppI18n.t('Send a file to the PC', 'إرسال ملف إلى الكمبيوتر'),
                onPressed: _sending ? null : _attachFile,
                icon: const Icon(Icons.attach_file),
              ),
              Expanded(
                child: TextField(
                  controller: _controller,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  decoration: InputDecoration(
                    hintText: AppI18n.t('Ask your assistant…', 'اسأل مساعدك الشخصي…'),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(color: cs.outlineVariant),
                    ),
                  ),
                  onSubmitted: _send,
                ),
              ),
              const SizedBox(width: 6),
              IconButton.filledTonal(
                tooltip: AppI18n.t('Speak', 'تحدث'),
                onPressed: _sending ? null : _listenVoiceCommand,
                icon: const Icon(Icons.mic),
              ),
              const SizedBox(width: 4),
              IconButton.filled(
                tooltip: AppI18n.t('Send', 'إرسال'),
                onPressed: _sending ? null : () => _send(_controller.text),
                icon: const Icon(Icons.send),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
