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
import '../widgets/ui_kit.dart';
import 'calls_screen.dart';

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
  static const MethodChannel _native = MethodChannel('personal_assistant/notifications');

  List<AssistantMessage> _messages = [];
  bool _loading = true;
  bool _notifAccessEnabled = true;
  String _priorityFilter = 'all';
  String _query = '';
  String _view = 'messages';
  String? _error;
  final Set<int> _expanded = <int>{};
  final Set<int> _busy = <int>{};
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.sync?.revision.addListener(_silentReload);
    _load();
  }

  @override
  void dispose() {
    widget.sync?.revision.removeListener(_silentReload);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _silentReload() => _load(showSpinner: false);

  Future<void> _load({bool showSpinner = true}) async {
    if (showSpinner) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      bool notifOk = true;
      try {
        notifOk = await _native.invokeMethod<bool>('isNotificationAccessEnabled') ?? true;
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
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (showSpinner || _messages.isEmpty) _error = Ui.err(e);
        _loading = false;
      });
    }
  }

  /// Sends [text] as the reply: directly (SMTP/Gmail) when possible, otherwise
  /// opens WhatsApp / SMS / mail with the text ready.
  Future<void> _deliver(AssistantMessage msg, String text) async {
    setState(() => _busy.add(msg.id));
    try {
      final token = await widget.sync?.getGmailAccessToken();
      final sentVia = await widget.api.sendReply(
        msg.id,
        text,
        gmailAccessToken: token,
        message: msg,
      );
      if (!mounted) return;
      if (sentVia == 'smtp' || sentVia == 'gmail') {
        Ui.toast(context, AppI18n.t('Sent to ${msg.senderName} ✓', 'تم الإرسال إلى ${msg.senderName} ✓'));
      } else {
        final err = await VoiceAssistant.launchWithNumberFallback(
          context,
          device: widget.device,
          channel: msg.channel,
          address: msg.senderAddress,
          senderName: msg.senderName,
          subject: msg.subject.isEmpty ? 'Re: Message' : 'Re: ${msg.subject}',
          body: text,
        );
        if (err != null && mounted) Ui.toast(context, err);
      }
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    } finally {
      if (mounted) setState(() => _busy.remove(msg.id));
    }
    await _load(showSpinner: false);
  }

  Future<void> _quickSend(AssistantMessage msg) async {
    if (msg.suggestedReply.trim().isEmpty) return _openReplyDialog(msg);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppI18n.t('Send this reply to ${msg.senderName}?', 'إرسال هذا الرد إلى ${msg.senderName}؟')),
        content: SingleChildScrollView(child: SelectableText(msg.suggestedReply)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppI18n.t('Cancel', 'إلغاء')),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'edit'),
            child: Text(AppI18n.t('Edit', 'تعديل')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'send'),
            child: Text(AppI18n.t('Send', 'إرسال')),
          ),
        ],
      ),
    );
    if (action == 'send') {
      await _deliver(msg, msg.suggestedReply);
    } else if (action == 'edit') {
      await _openReplyDialog(msg);
    }
  }

  Future<void> _openReplyDialog(AssistantMessage msg) async {
    final ctrl = TextEditingController(text: msg.suggestedReply);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppI18n.t('Reply to ${msg.senderName}', 'الرد على ${msg.senderName}')),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            maxLines: 8,
            minLines: 4,
            decoration: InputDecoration(
              labelText: AppI18n.t('Reply', 'الرد'),
              alignLabelWithHint: true,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppI18n.t('Cancel', 'إلغاء')),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.send, size: 18),
            label: Text(AppI18n.t('Send', 'إرسال')),
          ),
        ],
      ),
    );
    final text = ctrl.text.trim();
    Future.delayed(const Duration(milliseconds: 400), ctrl.dispose);
    if (confirmed != true || text.isEmpty) return;
    await _deliver(msg, text);
  }

  Future<void> _setStatus(AssistantMessage m, String status) async {
    try {
      await widget.api.setMessageStatus(m.id, status);
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    }
  }

  Future<void> _delete(AssistantMessage m) async {
    final ok = await Ui.confirm(
      context,
      title: AppI18n.t('Delete this message?', 'حذف هذه الرسالة؟'),
      message: AppI18n.t('It is removed from Personaa only, not from WhatsApp or your mailbox.',
          'تُحذف من بيرسونا فقط، وليس من واتساب أو بريدك.'),
      confirmLabel: AppI18n.t('Delete', 'حذف'),
      destructive: true,
    );
    if (!ok) return;
    try {
      await widget.api.deleteMessage(m.id);
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    }
  }

  Future<void> _changePriority(AssistantMessage m, String p) async {
    try {
      await widget.api.updateMessagePriority(m.id, p);
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    }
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

    final senderCtrl = TextEditingController(text: AppI18n.t('WhatsApp contact', 'جهة اتصال واتساب'));
    String channel = 'whatsapp';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(AppI18n.t('Transcribe voice note', 'تفريغ رسالة صوتية')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: senderCtrl,
                decoration: InputDecoration(labelText: AppI18n.t('Sender name', 'اسم المرسل')),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: channel,
                decoration: InputDecoration(labelText: AppI18n.t('App', 'التطبيق')),
                items: [
                  for (final c in const ['whatsapp', 'telegram', 'teams', 'voice_note'])
                    DropdownMenuItem(value: c, child: Text(Ui.channelLabel(c))),
                ],
                onChanged: (v) => setLocal(() => channel = v ?? 'whatsapp'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(AppI18n.t('Cancel', 'إلغاء')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(AppI18n.t('Transcribe & analyze', 'تفريغ وتحليل')),
            ),
          ],
        ),
      ),
    );
    final sender = senderCtrl.text.trim();
    Future.delayed(const Duration(milliseconds: 400), senderCtrl.dispose);
    if (ok != true || !mounted) return;
    final ext = (picked.extension ?? 'ogg').toLowerCase();
    final mime = ext == 'mp3'
        ? 'audio/mpeg'
        : ext == 'wav'
            ? 'audio/wav'
            : (ext == 'm4a' || ext == 'aac')
                ? 'audio/mp4'
                : 'audio/ogg';
    setState(() => _loading = true);
    try {
      await widget.api.ingestVoiceMessage(
        channel: channel,
        senderName: sender.isEmpty ? 'Contact' : sender,
        senderAddress: sender,
        audioBytes: bytes,
        mimeType: mime,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      Ui.toast(context, AppI18n.t('Voice transcription error: ${Ui.err(e)}', 'خطأ في التفريغ: ${Ui.err(e)}'));
    }
  }

  List<AssistantMessage> get _filtered {
    final q = _query.trim().toLowerCase();
    return _messages.where((m) {
      if (_priorityFilter == 'done') {
        if (m.status == 'unread') return false;
      } else if (_priorityFilter != 'all' && m.priority != _priorityFilter) {
        return false;
      }
      if (q.isEmpty) return true;
      return '${m.senderName} ${m.subject} ${m.body} ${m.needsSummary}'.toLowerCase().contains(q);
    }).toList();
  }

  Widget _accessBanner() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Card(
        color: cs.errorContainer.withValues(alpha: 0.55),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppI18n.t('Message reader is off', 'قارئ الرسائل متوقف'),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(AppI18n.t(
                'To capture WhatsApp, SMS, Teams, Telegram and email notifications: '
                    '1) App info → ⋮ → "Allow restricted settings", '
                    '2) Notification access → turn on "Personal Assistant Message Reader".',
                'لالتقاط إشعارات واتساب والرسائل والبريد: '
                    '1) معلومات التطبيق ← ⋮ ← "السماح بالإعدادات المقيدة"، '
                    '2) الوصول إلى الإشعارات ← فعّل "Personal Assistant Message Reader".',
              )),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () async {
                      try {
                        await _native.invokeMethod('openAppDetailsSettings');
                      } catch (_) {}
                    },
                    child: Text(AppI18n.t('1. App info', '١. معلومات التطبيق')),
                  ),
                  FilledButton(
                    onPressed: () async {
                      try {
                        await _native.invokeMethod('openNotificationAccessSettings');
                      } catch (_) {}
                    },
                    child: Text(AppI18n.t('2. Notification access', '٢. الوصول للإشعارات')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _messageCard(AssistantMessage m) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final expanded = _expanded.contains(m.id);
    final busy = _busy.contains(m.id);
    final pColor = Ui.priorityColor(m.priority, cs);
    final done = m.status != 'unread';
    final preview = m.needsSummary.isNotEmpty
        ? m.needsSummary
        : (m.subject.isNotEmpty ? m.subject : m.body);
    return Dismissible(
      key: ValueKey('msg-${m.id}'),
      background: Container(
        alignment: AlignmentDirectional.centerStart,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        color: const Color(0xFF2E7D32).withValues(alpha: 0.85),
        child: Icon(done ? Icons.mark_email_unread : Icons.done_all, color: Colors.white),
      ),
      secondaryBackground: Container(
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        color: cs.error,
        child: Icon(Icons.delete_outline, color: cs.onError),
      ),
      confirmDismiss: (dir) async {
        if (dir == DismissDirection.startToEnd) {
          await _setStatus(m, done ? 'unread' : 'done');
        } else {
          await _delete(m);
        }
        return false; // the list reloads itself
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Card(
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => setState(() => expanded ? _expanded.remove(m.id) : _expanded.add(m.id)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: pColor.withValues(alpha: 0.14),
                        child: Icon(Ui.channelIcon(m.channel), size: 18, color: pColor),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              m.senderName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tt.titleSmall?.copyWith(
                                fontWeight: done ? FontWeight.w500 : FontWeight.w700,
                              ),
                            ),
                            Text(
                              '${Ui.channelLabel(m.channel)} · ${Ui.friendlyTime(m.receivedAt)}',
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: AppI18n.t('Change priority', 'تغيير الأولوية'),
                        onSelected: (v) => _changePriority(m, v),
                        itemBuilder: (_) => [
                          for (final p in const ['critical', 'action_needed', 'attention', 'not_important'])
                            PopupMenuItem(value: p, child: Text(Ui.priorityLabel(p))),
                        ],
                        child: Pill(Ui.priorityLabel(m.priority), color: pColor),
                      ),
                    ],
                  ),
                  if (m.subject.isNotEmpty && expanded) ...[
                    const SizedBox(height: 8),
                    Text(m.subject, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    expanded ? m.body : preview,
                    maxLines: expanded ? null : 2,
                    overflow: expanded ? null : TextOverflow.ellipsis,
                  ),
                  if (expanded) ...[
                    if (m.analysis.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: cs.secondaryContainer.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${AppI18n.t('AI analysis', 'تحليل الذكاء الاصطناعي')}: ${m.analysis}',
                          style: tt.bodySmall,
                        ),
                      ),
                    ],
                    if (m.suggestedReply.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: cs.primaryContainer.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${AppI18n.t('Suggested reply', 'الرد المقترح')}: ${m.suggestedReply}',
                          style: tt.bodySmall,
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      if (m.status == 'replied')
                        Pill(AppI18n.t('Replied', 'تم الرد'), color: const Color(0xFF2E7D32), icon: Icons.check)
                      else if (m.status == 'done')
                        Pill(AppI18n.t('Done', 'منجز'), color: cs.outline, icon: Icons.done_all),
                      const Spacer(),
                      if (busy)
                        const Padding(
                          padding: EdgeInsets.all(8),
                          child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                        )
                      else ...[
                        IconButton(
                          tooltip: done ? AppI18n.t('Mark unread', 'تعليم كغير مقروء') : AppI18n.t('Mark done', 'تعليم كمنجز'),
                          icon: Icon(done ? Icons.mark_email_unread_outlined : Icons.done_all),
                          onPressed: () => _setStatus(m, done ? 'unread' : 'done'),
                        ),
                        TextButton(
                          onPressed: () => _quickSend(m),
                          child: Text(AppI18n.t('Quick send', 'إرسال سريع')),
                        ),
                        FilledButton.tonal(
                          onPressed: () => _openReplyDialog(m),
                          child: Text(AppI18n.t('Reply', 'رد')),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _messagesView() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return ErrorState(message: _error!, onRetry: _load);
    final filtered = _filtered;
    final counts = <String, int>{
      for (final p in const ['critical', 'action_needed', 'attention', 'not_important'])
        p: _messages.where((m) => m.priority == p && m.status == 'unread').length,
    };
    return RefreshIndicator(
      onRefresh: () async {
        await widget.sync?.syncNow();
        await _load(showSpinner: false);
      },
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: AppI18n.t('Search messages', 'ابحث في الرسائل'),
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.isEmpty
                      ? IconButton(
                          tooltip: AppI18n.t('Transcribe voice note', 'تفريغ رسالة صوتية'),
                          icon: const Icon(Icons.mic_none),
                          onPressed: _pickAndTranscribeVoiceNote,
                        )
                      : IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                children: [
                  for (final opt in [
                    ('all', AppI18n.t('All', 'الكل'), _messages.length),
                    ('critical', Ui.priorityLabel('critical'), counts['critical']!),
                    ('action_needed', Ui.priorityLabel('action_needed'), counts['action_needed']!),
                    ('attention', Ui.priorityLabel('attention'), counts['attention']!),
                    ('not_important', Ui.priorityLabel('not_important'), counts['not_important']!),
                    ('done', AppI18n.t('Done', 'منجز'), _messages.where((m) => m.status != 'unread').length),
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text('${opt.$2} (${opt.$3})'),
                        selected: _priorityFilter == opt.$1,
                        onSelected: (_) => setState(() => _priorityFilter = opt.$1),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (!_notifAccessEnabled) SliverToBoxAdapter(child: _accessBanner()),
          if (filtered.isEmpty)
            SliverToBoxAdapter(
              child: EmptyState(
                icon: Icons.inbox_outlined,
                title: _messages.isEmpty
                    ? AppI18n.t('No messages yet', 'لا توجد رسائل بعد')
                    : AppI18n.t('Nothing here', 'لا يوجد شيء هنا'),
                message: _messages.isEmpty
                    ? AppI18n.t('Pull down to sync, or transcribe a WhatsApp/Telegram voice note.',
                        'اسحب للأسفل للمزامنة، أو فرّغ رسالة صوتية من واتساب.')
                    : AppI18n.t('Try another filter or search.', 'جرّب فلتراً أو بحثاً آخر.'),
                action: _messages.isEmpty
                    ? OutlinedButton.icon(
                        onPressed: _pickAndTranscribeVoiceNote,
                        icon: const Icon(Icons.mic),
                        label: Text(AppI18n.t('Transcribe voice note', 'تفريغ رسالة صوتية')),
                      )
                    : null,
              ),
            )
          else
            SliverList.builder(
              itemCount: filtered.length,
              itemBuilder: (ctx, i) => _messageCard(filtered[i]),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              segments: [
                ButtonSegment(
                  value: 'messages',
                  icon: const Icon(Icons.forum_outlined),
                  label: Text(AppI18n.t('Messages', 'الرسائل')),
                ),
                ButtonSegment(
                  value: 'calls',
                  icon: const Icon(Icons.call_outlined),
                  label: Text(AppI18n.t('Calls', 'المكالمات')),
                ),
              ],
              selected: {_view},
              onSelectionChanged: (s) => setState(() => _view = s.first),
            ),
          ),
        ),
        Expanded(
          child: _view == 'calls'
              ? CallsScreen(api: widget.api, device: widget.device, sync: widget.sync)
              : _messagesView(),
        ),
      ],
    );
  }
}
