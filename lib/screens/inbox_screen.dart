import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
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
  bool _notifAccessEnabled = true;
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
      bool notifOk = true;
      try {
        const ch = MethodChannel('personal_assistant/notifications');
        notifOk = await ch.invokeMethod<bool>('isNotificationAccessEnabled') ?? true;
      } catch (_) {}
      final list = await widget.api.fetchMessages();
      if (!mounted) return;
      setState(() {
        _messages = list;
        _notifAccessEnabled = notifOk;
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

  Future<void> _pickAndTranscribeVoiceNote() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['ogg', 'opus', 'm4a', 'mp3', 'wav', 'aac'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    final bytes = picked.bytes ??
        (picked.path != null ? await File(picked.path!).readAsBytes() : null);
    if (bytes == null || !mounted) return;

    final senderCtrl = TextEditingController(text: 'WhatsApp Contact');
    String channel = 'whatsapp';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Transcribe Voice Note'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: senderCtrl,
                decoration: const InputDecoration(labelText: 'Sender Name'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: channel,
                decoration: const InputDecoration(labelText: 'App / Channel'),
                items: const [
                  DropdownMenuItem(value: 'whatsapp', child: Text('WhatsApp')),
                  DropdownMenuItem(value: 'telegram', child: Text('Telegram')),
                  DropdownMenuItem(value: 'teams', child: Text('Teams')),
                  DropdownMenuItem(value: 'voice_note', child: Text('Voice Note')),
                ],
                onChanged: (v) => setLocal(() => channel = v ?? 'whatsapp'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Transcribe & Analyze'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final ext = (picked.extension ?? 'ogg').toLowerCase();
    final mime = ext == 'mp3'
        ? 'audio/mpeg'
        : ext == 'wav'
            ? 'audio/wav'
            : ext == 'm4a'
                ? 'audio/mp4'
                : 'audio/ogg';
    setState(() => _loading = true);
    try {
      await widget.api.ingestVoiceMessage(
        channel: channel,
        senderName:
            senderCtrl.text.trim().isEmpty ? 'Contact' : senderCtrl.text.trim(),
        senderAddress: senderCtrl.text.trim(),
        audioBytes: bytes,
        mimeType: mime,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Voice transcription error: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      ElevatedButton(onPressed: _load, child: const Text('Retry')),
                    ],
                  ),
                )
              : _messages.isEmpty
                  ? RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          if (!_notifAccessEnabled)
                            Card(
                              color: Colors.amber.shade50,
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Message & Email Reader is OFF',
                                      style: TextStyle(fontWeight: FontWeight.bold),
                                    ),
                                    const SizedBox(height: 6),
                                    const Text(
                                      'To read WhatsApp, SMS, Teams, Telegram & Email notifications on Android:\n'
                                      '1) Tap "App Info", then ⋮ (top-right) -> "Allow restricted settings"\n'
                                      '2) Tap "Notification Access" and turn ON "Personal Assistant Message Reader".',
                                    ),
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        OutlinedButton(
                                          onPressed: () async {
                                            const ch = MethodChannel('personal_assistant/notifications');
                                            try {
                                              await ch.invokeMethod('openAppDetailsSettings');
                                            } catch (_) {}
                                          },
                                          child: const Text('1. App Info'),
                                        ),
                                        FilledButton(
                                          onPressed: () async {
                                            const ch = MethodChannel('personal_assistant/notifications');
                                            try {
                                              await ch.invokeMethod('openNotificationAccessSettings');
                                            } catch (_) {}
                                          },
                                          child: const Text('2. Notification Access'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          const Padding(
                            padding: EdgeInsets.all(24),
                            child: Center(
                              child: Text(
                                'No emails or messages yet.\nPull to refresh or tap "Voice Note" to transcribe a WhatsApp/Telegram audio.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        itemCount: _messages.length,
                        itemBuilder: (ctx, i) {
                          final m = _messages[i];
                          return Card(
                            margin: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Chip(label: Text(m.channel.toUpperCase())),
                                      const SizedBox(width: 6),
                                      Chip(
                                        label: Text(
                                            m.intentType.replaceAll('_', ' ')),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          m.senderName,
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleMedium,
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
                                    Text(
                                      m.subject,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                  const SizedBox(height: 6),
                                  Text(m.body),
                                  const Divider(height: 16),
                                  if (m.needsSummary.isNotEmpty)
                                    Text(
                                      'Needs/Summary: ${m.needsSummary}',
                                      style:
                                          Theme.of(context).textTheme.bodySmall,
                                    ),
                                  Text(
                                    'AI Analysis: ${m.analysis}',
                                    style:
                                        Theme.of(context).textTheme.bodySmall,
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Text(m.status == 'replied'
                                          ? 'Replied'
                                          : 'Pending'),
                                      const Spacer(),
                                      TextButton(
                                        onPressed: () async {
                                          await widget.api
                                              .sendReply(m.id, m.suggestedReply);
                                          await widget.device.launchEmailOrSms(
                                            channel: m.channel,
                                            address: m.senderAddress,
                                            subject: m.subject.isEmpty
                                                ? 'Re: Message'
                                                : 'Re: ${m.subject}',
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
                    ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _pickAndTranscribeVoiceNote,
        icon: const Icon(Icons.mic),
        label: const Text('Voice Note'),
      ),
    );
  }
}
