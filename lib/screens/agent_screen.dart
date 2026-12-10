import 'package:material_ui/material_ui.dart';
import '../services/api_client.dart';
import '../services/device_bridge.dart';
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

  static const _quickPrompts = [
    'Daily briefing',
    'Summarize critical & action needed messages',
    'Summarize all my calls',
    'What appointments do I have today?',
    'Open WhatsApp',
    'Walking & running tracks near me',
    'What is the weather today?',
    'What are today\'s prayer times?',
  ];

  Future<String?> _tryLocalDeviceCommand(String trimmed) async {
    final openMatch = RegExp(
      r'^(?:open|launch|start|افتح)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (openMatch != null && widget.device != null) {
      final target = openMatch.group(1)!.trim();
      final ok = await widget.device!.openInstalledApp(target);
      return ok
          ? 'Opening $target...'
          : 'Could not find an installed app matching "$target".';
    }

    final sendMatch = RegExp(
      r'^(?:send|write|message|أرسل|راسل)\s+(?:a\s+)?(whatsapp|email|sms|text)\s+(?:to|إلى)\s+(.+?)\s+(?:saying|with|that|:|\-)\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (sendMatch != null && widget.device != null) {
      final rawChan = sendMatch.group(1)!.toLowerCase();
      final channel = rawChan == 'text' ? 'sms' : rawChan;
      final recipient = sendMatch.group(2)!.trim();
      final msgBody = sendMatch.group(3)!.trim();
      final err = await widget.device!.launchEmailOrSms(
        channel: channel,
        address: recipient,
        senderName: recipient,
        subject: 'Message',
        body: msgBody,
      );
      return err ?? 'Opened $channel to send your message to $recipient.';
    }
    return null;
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
            itemCount: _quickPrompts.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (ctx, i) => ActionChip(
              label: Text(_quickPrompts[i]),
              onPressed: () => _send(_quickPrompts[i]),
            ),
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
                  decoration: const InputDecoration(
                    hintText: 'Ask your assistant...',
                    border: OutlineInputBorder(),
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
