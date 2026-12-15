import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import 'ui_kit.dart';

Color _statusColor(String status, ColorScheme cs) {
  switch (status) {
    case 'open':
      return const Color(0xFFEF6C00);
    case 'waiting':
      return const Color(0xFF6A1B9A);
    case 'other':
    case 'handed_off':
      return const Color(0xFF1565C0);
    case 'resolved':
      return const Color(0xFF2E7D32);
    default:
      return cs.outline;
  }
}

IconData _statusIcon(String status) {
  switch (status) {
    case 'open':
      return Icons.person_outline;
    case 'waiting':
      return Icons.hourglass_bottom;
    case 'other':
      return Icons.groups_outlined;
    case 'handed_off':
      return Icons.swap_horiz;
    case 'resolved':
      return Icons.check_circle_outline;
    default:
      return Icons.info_outline;
  }
}

/// Small pills under a message: how you were addressed (To / Cc / named / shared / mentioned) and where its conversation stands.
class ChainBar extends StatelessWidget {
  const ChainBar({super.key, required this.m, required this.api, this.onChanged});
  final AssistantMessage m;
  final ApiClient api;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pills = <Widget>[];
    if (m.addressedRole == 'cc') {
      pills.add(Pill(AppI18n.t('You are in Cc', 'أنت في النسخة (Cc)'), color: cs.outline, icon: Icons.content_copy_outlined));
    } else if (m.addressedRole == 'list') {
      pills.add(Pill(AppI18n.t('Via list / Bcc', 'عبر قائمة / نسخة مخفية'), color: cs.outline, icon: Icons.alternate_email));
    }
    if (m.addressedTo == 'shared') {
      pills.add(Pill(AppI18n.t('Sent to several people', 'أُرسلت لعدة أشخاص'), color: const Color(0xFF1565C0), icon: Icons.people_outline));
    }
    if (m.addressedRole == 'named' && m.actionRequired) {
      pills.add(Pill(AppI18n.t('Your name is on the action', 'اسمك على المهمة'), color: const Color(0xFFEF6C00), icon: Icons.assignment_ind_outlined));
    }
    if (m.mentionedOnly) {
      pills.add(Pill(AppI18n.t('Mentions you', 'يذكرك'), color: cs.outline, icon: Icons.alternate_email));
    }
    final label = AppI18n.t(m.threadLabel, m.threadLabelAr);
    if (m.threadId.isNotEmpty && label.isNotEmpty && (m.threadCount >= 2 || m.threadStatus != 'info')) {
      final c = _statusColor(m.threadStatus, cs);
      pills.add(InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => showThreadSheet(context, api, m.threadId, onChanged: onChanged),
        child: Pill(
          m.threadCount >= 2 ? '$label · ${AppI18n.t('chain', 'سلسلة')} ${m.threadCount}' : label,
          color: c,
          icon: Icons.account_tree_outlined,
        ),
      ));
    }
    if (pills.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(spacing: 6, runSpacing: 4, children: pills),
    );
  }
}

/// The specific actions a message asks (yours first, then other people's) and the suggested next step.
class ActionBlocks extends StatelessWidget {
  const ActionBlocks({super.key, required this.m});
  final AssistantMessage m;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final mine = m.actions.where((a) => a.mine).toList();
    final others = m.actions.where((a) => !a.mine && a.who.isNotEmpty).toList();
    if (mine.isEmpty && others.isEmpty && m.nextStep.isEmpty) return const SizedBox.shrink();
    String line(MessageAction a) => a.due.isEmpty ? a.text : '${a.text} (${a.due})';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (mine.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFEF6C00).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(AppI18n.t('Your actions', 'مهامك'), style: tt.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: const Color(0xFFEF6C00))),
                  for (final a in mine) Text('• ${line(a)}', style: tt.bodySmall),
                ],
              ),
            ),
          if (others.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(AppI18n.t('Asked of others', 'مطلوب من آخرين'), style: tt.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
                  for (final a in others) Text('• ${a.who}: ${line(a)}', style: tt.bodySmall),
                ],
              ),
            ),
          ],
          if (m.nextStep.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.tertiaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text('${AppI18n.t('Suggested next step', 'الخطوة المقترحة')}: ${m.nextStep}', style: tt.bodySmall),
            ),
          ],
        ],
      ),
    );
  }
}

String _when(String at) => at.length >= 16 ? at.substring(5, 16).replaceFirst('T', ' ') : at;

String _kindText(String kind, String handoffTo) {
  switch (kind) {
    case 'request':
      return AppI18n.t('asked you to act', 'طلب منك التصرف');
    case 'request_other':
      return AppI18n.t('asked someone else to act', 'طلب من شخص آخر التصرف');
    case 'promise':
      return AppI18n.t('promised to act', 'وعد بالتنفيذ');
    case 'handoff':
      return handoffTo.isEmpty ? AppI18n.t('passed it on', 'حوّل الموضوع') : AppI18n.t('passed it to $handoffTo', 'حوّل الموضوع إلى $handoffTo');
    case 'resolved':
      return AppI18n.t('said it is resolved', 'أفاد بأنه تم');
    case 'sent':
      return AppI18n.t('replied', 'ردّ');
    case 'done':
      return AppI18n.t('marked it done', 'علّمه كمنجز');
    case 'manual':
      return AppI18n.t('changed the status', 'غيّر الحالة');
    default:
      return AppI18n.t('wrote', 'كتب');
  }
}

IconData _kindIcon(String kind) {
  switch (kind) {
    case 'request':
      return Icons.assignment_ind_outlined;
    case 'request_other':
      return Icons.person_outline;
    case 'promise':
      return Icons.hourglass_bottom;
    case 'handoff':
      return Icons.swap_horiz;
    case 'resolved':
      return Icons.check_circle_outline;
    case 'sent':
      return Icons.reply;
    case 'done':
      return Icons.done_all;
    case 'manual':
      return Icons.edit_outlined;
    default:
      return Icons.mail_outline;
  }
}

Future<void> showThreadSheet(BuildContext context, ApiClient api, String threadId, {VoidCallback? onChanged}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.9,
      child: ThreadView(api: api, threadId: threadId, onChanged: onChanged),
    ),
  );
}

/// The whole conversation chain: who wrote what, who had the action after each message, and the original text of each.
class ThreadView extends StatefulWidget {
  const ThreadView({super.key, required this.api, required this.threadId, this.onChanged});
  final ApiClient api;
  final String threadId;
  final VoidCallback? onChanged;

  @override
  State<ThreadView> createState() => _ThreadViewState();
}

class _ThreadViewState extends State<ThreadView> {
  Map<String, dynamic>? _data;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await widget.api.fetchThread(widget.threadId);
      if (!mounted) return;
      setState(() {
        _data = d;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _set(String status, {String owner = ''}) async {
    setState(() => _busy = true);
    try {
      final d = await widget.api.setThreadStatus(widget.threadId, status, owner: owner);
      if (!mounted) return;
      setState(() => _data = d);
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final d = _data;
    if (_error != null && d == null) return ErrorState(message: _error!, onRetry: _load);
    if (d == null) return const Center(child: CircularProgressIndicator());
    final status = (d['status'] ?? 'info').toString();
    final events = [for (final e in (d['events'] as List? ?? const [])) if (e is Map) Map<String, dynamic>.from(e)];
    final label = AppI18n.t((d['label'] ?? '').toString(), (d['label_ar'] ?? '').toString());
    final owner = (d['owner_now'] ?? '').toString();
    String lastOther = '';
    for (final e in events.reversed) {
      final f = (e['from'] ?? '').toString();
      if (f.isNotEmpty && f != 'You') {
        lastOther = f;
        break;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text((d['subject'] ?? '').toString().isEmpty ? AppI18n.t('Conversation', 'محادثة') : (d['subject'] ?? '').toString(), style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 4, children: [
                Pill(label, color: _statusColor(status, cs), icon: _statusIcon(status)),
                Pill('${events.length} ${AppI18n.t('messages', 'رسائل')}', color: cs.outline, icon: Icons.mail_outline),
                if (owner.isNotEmpty && owner != 'me') Pill('${AppI18n.t('Now with', 'الآن عند')} $owner', color: const Color(0xFF1565C0), icon: Icons.person_pin_outlined),
              ]),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            itemCount: events.length,
            itemBuilder: (context, i) {
              final e = events[i];
              final kind = (e['kind'] ?? 'update').toString();
              final from = (e['from'] ?? '').toString();
              final byMe = from == 'You';
              final after = (e['status_after'] ?? '').toString();
              final ownerAfter = (e['owner_after'] ?? '').toString();
              final action = (e['action'] ?? '').toString();
              final text = (e['text'] ?? '').toString();
              final body = (e['body'] ?? '').toString();
              final subject = (e['subject'] ?? '').toString();
              return Card(
                margin: const EdgeInsets.symmetric(vertical: 4),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Icon(_kindIcon(kind), size: 18, color: _statusColor(after, cs)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${byMe ? AppI18n.t('You', 'أنت') : from} ${_kindText(kind, (e['handoff_to'] ?? '').toString())}',
                            style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(_when((e['at'] ?? '').toString()), style: tt.bodySmall),
                      ]),
                      if (action.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(action, style: tt.bodyMedium)),
                      if (text.isNotEmpty && text != action) Padding(padding: const EdgeInsets.only(top: 2), child: Text(text, style: tt.bodySmall)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 4, children: [
                        if (after.isNotEmpty)
                          Pill(
                            after == 'resolved'
                                ? AppI18n.t('Resolved', 'تم الحل')
                                : ownerAfter == 'me'
                                    ? AppI18n.t('With you', 'عندك')
                                    : ownerAfter.isEmpty
                                        ? AppI18n.t('No action', 'لا إجراء')
                                        : '${AppI18n.t('With', 'عند')} $ownerAfter',
                            color: _statusColor(after, cs),
                            icon: _statusIcon(after),
                          ),
                      ]),
                      if (body.isNotEmpty)
                        Theme(
                          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                          child: ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            childrenPadding: const EdgeInsets.only(bottom: 8),
                            dense: true,
                            title: Text(AppI18n.t('View the original', 'عرض الأصل'), style: tt.bodySmall?.copyWith(fontWeight: FontWeight.w600, color: cs.primary)),
                            children: [
                              if (subject.isNotEmpty) Align(alignment: AlignmentDirectional.centerStart, child: Text(subject, style: const TextStyle(fontWeight: FontWeight.w600))),
                              Align(alignment: AlignmentDirectional.centerStart, child: SelectableText(body)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Wrap(spacing: 8, runSpacing: 4, children: [
            if (status != 'resolved')
              FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _set('resolved'),
                icon: const Icon(Icons.check),
                label: Text(AppI18n.t('Mark resolved', 'تم الحل')),
              ),
            if (status != 'open')
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _set('open'),
                icon: const Icon(Icons.person_outline),
                label: Text(status == 'resolved' ? AppI18n.t('Reopen for me', 'أعد فتحه عليّ') : AppI18n.t('It is on me', 'المهمة عليّ')),
              ),
            if (status != 'waiting' && status != 'resolved' && lastOther.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _set('waiting', owner: lastOther),
                icon: const Icon(Icons.hourglass_bottom),
                label: Text('${AppI18n.t('Waiting on', 'بانتظار')} $lastOther'),
              ),
          ]),
        ),
      ],
    );
  }
}

/// All conversation chains: what is still open, who has each one, and what is resolved.
class ThreadsScreen extends StatefulWidget {
  const ThreadsScreen({super.key, required this.api});
  final ApiClient api;

  @override
  State<ThreadsScreen> createState() => _ThreadsScreenState();
}

class _ThreadsScreenState extends State<ThreadsScreen> {
  String _filter = 'active';
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final l = await widget.api.fetchThreads(status: _filter);
      if (!mounted) return;
      setState(() {
        _items = l;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(AppI18n.t('Conversations', 'المحادثات'))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Wrap(spacing: 8, children: [
              for (final f in const [('active', 'Open', 'مفتوحة'), ('resolved', 'Resolved', 'منتهية'), ('', 'All', 'الكل')])
                ChoiceChip(
                  label: Text(AppI18n.t(f.$2, f.$3)),
                  selected: _filter == f.$1,
                  onSelected: (_) {
                    setState(() => _filter = f.$1);
                    _load();
                  },
                ),
            ]),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? ErrorState(message: _error!, onRetry: _load)
                    : _items.isEmpty
                        ? Center(child: Text(AppI18n.t('No conversations here yet.', 'لا توجد محادثات هنا بعد.')))
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.builder(
                              itemCount: _items.length,
                              itemBuilder: (context, i) {
                                final t = _items[i];
                                final status = (t['status'] ?? 'info').toString();
                                final subject = (t['subject'] ?? '').toString();
                                final last = (t['last'] ?? '').toString();
                                return ListTile(
                                  leading: Icon(_statusIcon(status), color: _statusColor(status, cs)),
                                  title: Text(subject.isEmpty ? last : subject, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  subtitle: Text(
                                    '${AppI18n.t((t['label'] ?? '').toString(), (t['label_ar'] ?? '').toString())} · ${t['count']} ${AppI18n.t('messages', 'رسائل')}'
                                    '${last.isNotEmpty && subject.isNotEmpty ? '\n$last' : ''}',
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  isThreeLine: last.isNotEmpty && subject.isNotEmpty,
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () async {
                                    await showThreadSheet(context, widget.api, (t['id'] ?? '').toString(), onChanged: _load);
                                    if (mounted) _load();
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
