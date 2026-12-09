import 'package:material_ui/material_ui.dart';
import '../services/api_client.dart';

class AgentScreen extends StatefulWidget {
  final ApiClient api;

  const AgentScreen({super.key, required this.api});

  @override
  State<AgentScreen> createState() => _AgentScreenState();
}

class _AgentScreenState extends State<AgentScreen> {
  final TextEditingController _controller = TextEditingController();
  final List<Map<String, String>> _history = [];
  bool _sending = false;

  static const _quickPrompts = [
    'Summarize my emails and tell me what action to take',
    'What appointments do I have today?',
    'What is the weather today?',
    'What are today\'s prayer times?',
    'What matches are tonight?',
    'Check my exercise reminders',
  ];

  Future<void> _send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _sending) return;
    _controller.clear();
    setState(() {
      _history.add({'role': 'user', 'text': trimmed});
      _sending = true;
    });
    try {
      final reply = await widget.api.askAgent(trimmed);
      if (!mounted) return;
      setState(() {
        _history.add({'role': 'assistant', 'text': reply});
        _sending = false;
      });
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
