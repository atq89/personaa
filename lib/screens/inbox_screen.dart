import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/auto_sync_service.dart';
import '../services/device_bridge.dart';
import '../services/voice_assistant.dart';

class InboxScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge device;
  final AutoSyncService? sync;

  const InboxScreen({
    super.key,
    required this.api,
    required this.device,
    this.sync,
  });

  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  List<AssistantMessage> _messages = [];
  bool _loading = true;
  bool _notifAccessEnabled = true;
  String _priorityFilter = 'all';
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
      if (widget.api.isStandalone) {
        await widget.api.local.cleanupDuplicateMessages();
      }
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
    final token = await widget.sync?.getGmailAccessToken();
    final sentVia = await widget.api.sendReply(
      msg.id,
      ctrl.text,
      gmailAccessToken: token,
      message: msg,
    );
    if (sentVia == 'smtp' || sentVia == 'gmail') {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Email sent directly to ${msg.senderName} ($sentVia)!')),
        );
      }
    } else {
      final err = mounted
          ? await VoiceAssistant.launchWithNumberFallback(
              context,
              device: widget.device,
              channel: msg.channel,
              address: msg.senderAddress,
              senderName: msg.senderName,
              subject: msg.subject.isEmpty ? 'Re: Message' : 'Re: ${msg.subject}',
              body: ctrl.text,
            )
          : null;
      if (err != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      }
    }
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
                                'No emails or messages yet.\nPull to refresh or tap below to transcribe a WhatsApp/Telegram voice note.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                          Center(
                            child: OutlinedButton.icon(
                              onPressed: _pickAndTranscribeVoiceNote,
                              icon: const Icon(Icons.mic),
                              label: const Text('Transcribe Voice Note'),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Column(
                      children: [
                        SizedBox(
                          height: 50,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ActionChip(
                                  avatar: const Icon(Icons.sync, size: 16),
                                  label: Text(AppI18n.t('Sync All', 'مزامنة الكل')),
                                  onPressed: () async {
                                    await widget.sync?.syncNow();
                                    await _load();
                                  },
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ActionChip(
                                  avatar: const Icon(Icons.mic, size: 16),
                                  label: Text(AppI18n.t('Voice Note', 'رسالة صوتية')),
                                  onPressed: _pickAndTranscribeVoiceNote,
                                ),
                              ),
                              for (final opt in [
                                ('all', AppI18n.t('All', 'الكل')),
                                ('critical', AppI18n.t('Critical', 'حرج')),
                                ('action_needed', AppI18n.t('Action Needed', 'يحتاج إجراء')),
                                ('attention', AppI18n.t('Need Attention', 'يحتاج متابعة')),
                                ('not_important', AppI18n.t('Not Important', 'غير مهم')),
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: Text(
                                      opt.$1 == 'all'
                                          ? '${opt.$2} (${_messages.length})'
                                          : '${opt.$2} (${_messages.where((m) => m.priority == opt.$1).length})',
                                    ),
                                    selected: _priorityFilter == opt.$1,
                                    onSelected: (_) =>
                                        setState(() => _priorityFilter = opt.$1),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: RefreshIndicator(
                            onRefresh: _load,
                            child: Builder(
                              builder: (ctx) {
                                final filtered = _priorityFilter == 'all'
                                    ? _messages
                                    : _messages
                                        .where((m) => m.priority == _priorityFilter)
                                        .toList();
                                if (filtered.isEmpty) {
                                  return ListView(
                                    children: const [
                                      Padding(
                                        padding: EdgeInsets.all(32),
                                        child: Center(
                                          child: Text('No messages in this filter.'),
                                        ),
                                      ),
                                    ],
                                  );
                                }
                                return ListView.builder(
                                  itemCount: filtered.length,
                                  itemBuilder: (ctx, i) {
                                    final m = filtered[i];
                                    final badgeColor = m.priority == 'critical'
                                        ? const Color(0xFFFFCDD2)
                                        : m.priority == 'action_needed'
                                            ? const Color(0xFFFFE0B2)
                                            : m.priority == 'attention'
                                                ? const Color(0xFFFFF9C4)
                                                : const Color(0xFFEEEEEE);
                                    final badgeLabel = m.priority == 'critical'
                                        ? AppI18n.t('Critical', 'حرج')
                                        : m.priority == 'action_needed'
                                            ? AppI18n.t('Action Needed', 'يحتاج إجراء')
                                            : m.priority == 'attention'
                                                ? AppI18n.t('Attention', 'متابعة')
                                                : AppI18n.t('Not Important', 'غير مهم');
                                    return Card(
                                      margin: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 6),
                                      child: Padding(
                                        padding: const EdgeInsets.all(12),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Chip(
                                                    label: Text(
                                                        m.channel.toUpperCase())),
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  child: Text(
                                                    m.senderName,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .titleMedium,
                                                  ),
                                                ),
                                                PopupMenuButton<String>(
                                                  onSelected: (val) async {
                                                    await widget.api
                                                        .updateMessagePriority(
                                                            m.id, val);
                                                    await _load();
                                                  },
                                                  itemBuilder: (_) => const [
                                                    PopupMenuItem(
                                                        value: 'critical',
                                                        child: Text('Critical')),
                                                    PopupMenuItem(
                                                        value: 'action_needed',
                                                        child:
                                                            Text('Action Needed')),
                                                    PopupMenuItem(
                                                        value: 'attention',
                                                        child:
                                                            Text('Need Attention')),
                                                    PopupMenuItem(
                                                        value: 'not_important',
                                                        child:
                                                            Text('Not Important')),
                                                  ],
                                                  child: Chip(
                                                    label: Text(badgeLabel),
                                                    backgroundColor: badgeColor,
                                                  ),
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
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall,
                                              ),
                                            Text(
                                              'AI Analysis: ${m.analysis}',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall,
                                            ),
                                            const SizedBox(height: 8),
                                            Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: [
                                                Text(m.status == 'replied'
                                                    ? AppI18n.t('Replied', 'تم الرد')
                                                    : AppI18n.t('Pending', 'معلق')),
                                                const Spacer(),
                                                TextButton(
                                                  onPressed: () async {
                                                    final token = await widget
                                                        .sync
                                                        ?.getGmailAccessToken();
                                                    final sentVia =
                                                        await widget.api
                                                            .sendReply(
                                                      m.id,
                                                      m.suggestedReply,
                                                      gmailAccessToken: token,
                                                      message: m,
                                                    );
                                                    if (sentVia == 'smtp' ||
                                                        sentVia == 'gmail') {
                                                      if (context.mounted) {
                                                        ScaffoldMessenger.of(
                                                                context)
                                                            .showSnackBar(SnackBar(
                                                                content: Text(
                                                                    'Email sent directly to ${m.senderName} ($sentVia)!')));
                                                      }
                                                    } else if (context.mounted) {
                                                      final err = await VoiceAssistant
                                                          .launchWithNumberFallback(
                                                        context,
                                                        device: widget.device,
                                                        channel: m.channel,
                                                        address:
                                                            m.senderAddress,
                                                        senderName:
                                                            m.senderName,
                                                        subject: m.subject
                                                                .isEmpty
                                                            ? 'Re: Message'
                                                            : 'Re: ${m.subject}',
                                                        body: m.suggestedReply,
                                                      );
                                                      if (err != null &&
                                                          context.mounted) {
                                                        ScaffoldMessenger.of(
                                                                context)
                                                            .showSnackBar(
                                                                SnackBar(
                                                                    content:
                                                                        Text(
                                                                            err)));
                                                      }
                                                    }
                                                    await _load();
                                                  },
                                                  child: Text(
                                                      AppI18n.t('Auto-Send AI', 'إرسال تلقائي')),
                                                ),
                                                const SizedBox(width: 8),
                                                FilledButton.tonal(
                                                  onPressed: () =>
                                                      _openReplyDialog(m),
                                                  child: Text(AppI18n.t(
                                                      'Review & Send', 'مراجعة وإرسال')),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
    );
  }
}
