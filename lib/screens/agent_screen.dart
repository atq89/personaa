import 'package:material_ui/material_ui.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/device_bridge.dart';
import '../services/voice_assistant.dart';
import '../services/voice_service.dart';

class AgentScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge? device;

  const AgentScreen({super.key, required this.api, this.device});

  @override
  State<AgentScreen> createState() => _AgentScreenState();
}

class _AgentScreenState extends State<AgentScreen> {
  final TextEditingController _controller = TextEditingController();
  final List<Map<String, String>> _history = [];
  bool _sending = false;
  bool _voiceOn = true;
  GoalDraftSession? _goalSession;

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
    super.dispose();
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
      prompt: 'Ask Personaa or say a command...',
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
    try {
      // 1. Active step-by-step goal conversation turn
      if (_goalSession != null) {
        final nextPrompt = _goalSession!.advance(trimmed);
        if (_goalSession!.cancelled) {
          _goalSession = null;
          final msg = nextPrompt ?? 'Cancelled.';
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
          final doneMsg =
              'Added your ${created.horizon} ${created.priority} goal "${created.title}" '
              '(${created.category}, reminder at ${created.reminderHhmm}) to Personaa!\n\n'
              'First tip: ${created.lastTip}';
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
      final reply = await widget.api.askAgent(
        trimmed,
        lat: coords?.lat,
        lon: coords?.lon,
        device: widget.device,
      );
      if (!mounted) return;
      setState(() {
        _history.add({'role': 'assistant', 'text': reply});
        _sending = false;
      });
      if (_voiceOn) {
        VoiceService.speak(reply, vault: widget.api.local.vault, force: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _history.add({'role': 'assistant', 'text': 'Error: $e'});
        _sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          height: 48,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            itemCount: _goalSession != null
                ? _goalSession!.quickOptions.length
                : _quickPrompts().length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (ctx, i) {
              final label = _goalSession != null
                  ? _goalSession!.quickOptions[i]
                  : _quickPrompts()[i];
              return ActionChip(
                label: Text(label),
                onPressed: () => _send(label),
              );
            },
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: _history.length,
            itemBuilder: (ctx, i) {
              final item = _history[i];
              final isUser = item['role'] == 'user';
              return Align(
                alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  padding: const EdgeInsets.all(12),
                  constraints: const BoxConstraints(maxWidth: 320),
                  decoration: BoxDecoration(
                    color: isUser
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(item['text'] ?? ''),
                ),
              );
            },
          ),
        ),
        if (_sending) const LinearProgressIndicator(),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  decoration: InputDecoration(
                    hintText: AppI18n.t('Ask your assistant...', 'اسأل مساعدك الشخصي...'),
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: _send,
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Speak voice command',
                onPressed: _sending ? null : _listenVoiceCommand,
                icon: const Icon(Icons.mic),
              ),
              IconButton(
                tooltip: _voiceOn ? 'Mute voice' : 'Unmute voice',
                onPressed: () async {
                  final next = !_voiceOn;
                  await VoiceService.setEnabled(next);
                  if (mounted) setState(() => _voiceOn = next);
                },
                icon: Icon(_voiceOn ? Icons.volume_up : Icons.volume_off),
              ),
              IconButton.filled(
                onPressed: () => _send(_controller.text),
                icon: const Icon(Icons.send),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
