import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/device_bridge.dart';

class InboxScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge device;

  const InboxScreen({super.key, required this.api, required this.device});

  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  List<AssistantMessage> _messages = [];
  bool _loading = true;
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
      final list = await widget.api.fetchMessages();
      if (!mounted) return;
      setState(() {
        _messages = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _openReplyDialog(AssistantMessage msg) async {
    final ctrl = TextEditingController(text: msg.suggestedReply);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Reply to ${msg.senderName}'),
        content: TextField(
          controller: ctrl,
          maxLines: 5,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            labelText: 'Suggested Reply',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.api.sendReply(msg.id, ctrl.text);
    await widget.device.launchEmailOrSms(
      channel: msg.channel,
      address: msg.senderAddress,
      subject: msg.subject.isEmpty ? 'Re: Message' : 'Re: ${msg.subject}',
      body: ctrl.text,
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }
    if (_messages.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: const [
            Padding(
              padding: EdgeInsets.all(32),
              child: Center(
                child: Text('No emails or messages yet. Pull to refresh.'),
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        itemCount: _messages.length,
        itemBuilder: (ctx, i) {
          final m = _messages[i];
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Chip(label: Text(m.channel.toUpperCase())),
                      const SizedBox(width: 6),
                      Chip(label: Text(m.intentType.replaceAll('_', ' '))),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          m.senderName,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      if (m.actionRequired)
                        const Chip(
                          label: Text('Action'),
                          backgroundColor: Color(0xFFFFE0B2),
                        ),
                    ],
                  ),
                  if (m.subject.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(m.subject, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                  const SizedBox(height: 6),
                  Text(m.body),
                  const Divider(height: 16),
                  if (m.needsSummary.isNotEmpty)
                    Text(
                      'Needs/Summary: ${m.needsSummary}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  Text(
                    'AI Analysis: ${m.analysis}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(m.status == 'replied' ? 'Replied' : 'Pending'),
                      const Spacer(),
                      TextButton(
                        onPressed: () async {
                          await widget.api.sendReply(m.id, m.suggestedReply);
                          await widget.device.launchEmailOrSms(
                            channel: m.channel,
                            address: m.senderAddress,
                            subject: m.subject.isEmpty ? 'Re: Message' : 'Re: ${m.subject}',
                            body: m.suggestedReply,
                          );
                          await _load();
                        },
                        child: const Text('Auto-Send AI'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: () => _openReplyDialog(m),
                        child: const Text('Review & Send'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
