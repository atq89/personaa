import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/auto_sync_service.dart';
import '../services/device_bridge.dart';
import '../services/voice_assistant.dart';
import '../services/voice_service.dart';
import '../widgets/ui_kit.dart';

/// Home dashboard: what needs the user now, what is next, and one goal nudge.
class TodayScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge device;
  final AutoSyncService sync;
  final void Function(int tabIndex) onOpenTab;
  final VoidCallback onOpenSettings;

  const TodayScreen({
    super.key,
    required this.api,
    required this.device,
    required this.sync,
    required this.onOpenTab,
    required this.onOpenSettings,
  });

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  static const MethodChannel _native = MethodChannel('personal_assistant/notifications');

  bool _loading = true;
  String _name = '';
  List<AssistantMessage> _urgent = [];
  int _unreadCount = 0;
  List<AppointmentEntry> _upcoming = [];
  LifeGoal? _focusGoal;
  int _recentCalls = 0;
  final List<(String, String, Future<void> Function())> _setupTodos = [];
  String? _briefing;
  bool _briefingBusy = false;

  @override
  void initState() {
    super.initState();
    widget.sync.revision.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.sync.revision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final api = widget.api;
    String name = '';
    var msgs = <AssistantMessage>[];
    var appts = <AppointmentEntry>[];
    var goals = <LifeGoal>[];
    var calls = <CallLogEntry>[];
    AssistantProfile? profile;
    try {
      profile = await api.fetchProfile();
      name = profile.name;
    } catch (_) {
      try {
        profile = await api.local.fetchProfile();
        name = profile.name;
      } catch (_) {}
    }
    try {
      msgs = await api.fetchMessages();
    } catch (_) {}
    try {
      appts = await api.fetchAppointments();
    } catch (_) {}
    try {
      goals = await api.fetchGoals();
    } catch (_) {}
    try {
      calls = await api.fetchCalls();
    } catch (_) {}

    final now = DateTime.now();
    final unread = msgs.where((m) => m.status == 'unread').toList();
    final urgent = unread
        .where((m) => m.priority == 'critical' || m.priority == 'action_needed')
        .toList()
      ..sort((a, b) => (a.priority == 'critical' ? 0 : 1).compareTo(b.priority == 'critical' ? 0 : 1));
    final upcoming = appts.where((a) {
      final e = DateTime.tryParse(a.endIso);
      return e != null && e.isAfter(now);
    }).toList()
      ..sort((a, b) => a.startIso.compareTo(b.startIso));
    final activeGoals = goals.where((g) => g.status != 'completed').toList();
    final recentCalls = calls.where((c) {
      final t = DateTime.tryParse(c.startedAt);
      return t != null && now.difference(t).inHours < 24;
    }).length;

    final todos = <(String, String, Future<void> Function())>[];
    var notifOk = true;
    try {
      notifOk = await _native.invokeMethod<bool>('isNotificationAccessEnabled') ?? true;
    } catch (_) {}
    if (!notifOk) {
      todos.add((
        AppI18n.t('Let Personaa read message notifications', 'اسمح لبيرسونا بقراءة إشعارات الرسائل'),
        AppI18n.t('Needed to capture WhatsApp, SMS, Teams and email.', 'لالتقاط رسائل واتساب والرسائل النصية والبريد.'),
        () async {
          try {
            await _native.invokeMethod('openNotificationAccessSettings');
          } catch (_) {}
        },
      ));
    }
    if (!await widget.device.isCallScreeningEnabled()) {
      todos.add((
        AppI18n.t('Turn on caller capture', 'فعّل التقاط المتصلين'),
        AppI18n.t('Set Personaa as the call-screening app so missed callers appear here.',
            'اجعل بيرسونا تطبيق فحص المكالمات ليظهر المتصلون هنا.'),
        () async {
          await widget.device.requestCallScreeningRole();
          await _load();
        },
      ));
    }
    if (api.isStandalone &&
        profile != null &&
        !profile.geminiApiKeySet &&
        !profile.openaiApiKeySet) {
      todos.add((
        AppI18n.t('Add an AI key or connect your PC server', 'أضف مفتاح ذكاء اصطناعي أو اربط خادم الكمبيوتر'),
        AppI18n.t('Smart replies and summaries need Gemini, OpenAI, or the PC server.',
            'الردود الذكية تحتاج Gemini أو OpenAI أو خادم الكمبيوتر.'),
        () async => widget.onOpenSettings(),
      ));
    }

    if (!mounted) return;
    setState(() {
      _name = name;
      _unreadCount = unread.length;
      _urgent = urgent.take(3).toList();
      _upcoming = upcoming.take(3).toList();
      _focusGoal = activeGoals.isEmpty ? null : activeGoals.first;
      _recentCalls = recentCalls;
      _setupTodos
        ..clear()
        ..addAll(todos);
      _loading = false;
    });
  }

  String _greeting() {
    final h = DateTime.now().hour;
    final who = (_name.isEmpty || _name == 'User') ? '' : ' ${_name.split(' ').first}';
    if (h < 12) return AppI18n.t('Good morning$who', 'صباح الخير$who');
    if (h < 17) return AppI18n.t('Good afternoon$who', 'مساء الخير$who');
    return AppI18n.t('Good evening$who', 'مساء الخير$who');
  }

  Future<void> _runBriefing() async {
    setState(() => _briefingBusy = true);
    try {
      final coords = await widget.device.getCurrentCoordinates();
      final text = await widget.api.buildDailyBriefing(lat: coords?.lat, lon: coords?.lon);
      if (!mounted) return;
      setState(() => _briefing = text);
      await VoiceService.speak(text.replaceAll(RegExp('[•▶⚠📅⏰🎯]'), ''), vault: widget.api.local.vault);
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    } finally {
      if (mounted) setState(() => _briefingBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    if (_loading) return const Center(child: CircularProgressIndicator());
    final now = DateTime.now();
    return RefreshIndicator(
      onRefresh: () async {
        await widget.sync.syncNow();
        await _load();
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Text(_greeting(), style: tt.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          Text(
            '${now.year}-${Ui.two(now.month)}-${Ui.two(now.day)} · '
            '${AppI18n.t('$_unreadCount unread', '$_unreadCount غير مقروءة')}',
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          _quickActions(cs),
          if (_briefing != null) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.wb_twilight, color: cs.primary),
                        const SizedBox(width: 8),
                        Expanded(child: Text(AppI18n.t('Daily briefing', 'الملخص اليومي'), style: tt.titleSmall)),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            VoiceService.stop();
                            setState(() => _briefing = null);
                          },
                        ),
                      ],
                    ),
                    SelectableText(_briefing!),
                  ],
                ),
              ),
            ),
          ],
          for (final todo in _setupTodos) ...[
            const SizedBox(height: 10),
            Card(
              color: cs.tertiaryContainer.withValues(alpha: 0.6),
              child: ListTile(
                leading: Icon(Icons.tips_and_updates_outlined, color: cs.onTertiaryContainer),
                title: Text(todo.$1),
                subtitle: Text(todo.$2),
                trailing: const Icon(Icons.chevron_right),
                onTap: todo.$3,
              ),
            ),
          ],
          SectionTitle(
            AppI18n.t('Needs you', 'يحتاج انتباهك'),
            trailing: TextButton(
              onPressed: () => widget.onOpenTab(1),
              child: Text(AppI18n.t('Inbox', 'الوارد')),
            ),
          ),
          if (_urgent.isEmpty)
            Card(
              child: ListTile(
                leading: const Icon(Icons.check_circle_outline, color: Color(0xFF2E7D32)),
                title: Text(AppI18n.t('Nothing urgent right now', 'لا يوجد شيء عاجل الآن')),
                subtitle: Text(AppI18n.t('Critical and action-needed messages show up here.',
                    'الرسائل الحرجة والتي تحتاج إجراء تظهر هنا.')),
              ),
            )
          else
            Card(
              child: Column(
                children: [
                  for (final m in _urgent)
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: Ui.priorityColor(m.priority, cs).withValues(alpha: 0.15),
                        child: Icon(Ui.channelIcon(m.channel), color: Ui.priorityColor(m.priority, cs)),
                      ),
                      title: Text(m.senderName, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        m.needsSummary.isNotEmpty ? m.needsSummary : (m.subject.isNotEmpty ? m.subject : m.body),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Pill(Ui.priorityLabel(m.priority), color: Ui.priorityColor(m.priority, cs)),
                      onTap: () => VoiceAssistant.runInteractiveCriticalFlow(
                        context,
                        api: widget.api,
                        device: widget.device,
                        msg: m,
                        totalCount: _urgent.length,
                        skipFirstPrompt: true,
                      ),
                    ),
                ],
              ),
            ),
          SectionTitle(
            AppI18n.t('Next up', 'التالي'),
            trailing: TextButton(
              onPressed: () => widget.onOpenTab(3),
              child: Text(AppI18n.t('Calendar', 'التقويم')),
            ),
          ),
          Card(
            child: _upcoming.isEmpty
                ? ListTile(
                    leading: const Icon(Icons.event_available_outlined),
                    title: Text(AppI18n.t('No upcoming appointments', 'لا توجد مواعيد قادمة')),
                  )
                : Column(
                    children: [
                      for (final a in _upcoming)
                        ListTile(
                          leading: const Icon(Icons.event_outlined),
                          title: Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            '${Ui.friendlyTime(a.startIso)}${a.withPerson.isNotEmpty ? ' · ${a.withPerson}' : ''}',
                          ),
                        ),
                    ],
                  ),
          ),
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(top: 12, end: 6),
                  child: _statTile(
                    cs,
                    icon: Icons.phone_callback_outlined,
                    value: '$_recentCalls',
                    label: AppI18n.t('calls in 24h', 'مكالمات خلال 24 ساعة'),
                    onTap: () => widget.onOpenTab(1),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(top: 12, start: 6),
                  child: _statTile(
                    cs,
                    icon: Icons.mark_email_unread_outlined,
                    value: '$_unreadCount',
                    label: AppI18n.t('unread messages', 'رسائل غير مقروءة'),
                    onTap: () => widget.onOpenTab(1),
                  ),
                ),
              ),
            ],
          ),
          SectionTitle(
            AppI18n.t('Goal focus', 'تركيز الهدف'),
            trailing: TextButton(
              onPressed: () => widget.onOpenTab(4),
              child: Text(AppI18n.t('Goals', 'الأهداف')),
            ),
          ),
          Card(
            child: _focusGoal == null
                ? ListTile(
                    leading: const Icon(Icons.flag_outlined),
                    title: Text(AppI18n.t('No active goal yet', 'لا يوجد هدف نشط بعد')),
                    trailing: const Icon(Icons.add),
                    onTap: () => VoiceAssistant.runInteractiveGoalFlow(
                      context,
                      api: widget.api,
                      device: widget.device,
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Ui.categoryIcon(_focusGoal!.category), color: cs.primary),
                            const SizedBox(width: 8),
                            Expanded(child: Text(_focusGoal!.title, style: tt.titleSmall)),
                            Text('${_focusGoal!.progressPct}%', style: const TextStyle(fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: _focusGoal!.progressPct / 100,
                            minHeight: 8,
                          ),
                        ),
                        if (_focusGoal!.lastTip.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(_focusGoal!.lastTip, style: TextStyle(color: cs.onSurfaceVariant)),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _quickActions(ColorScheme cs) {
    Widget action(IconData icon, String label, VoidCallback? onTap, {bool busy = false}) {
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Material(
            color: cs.primaryContainer.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(
                  children: [
                    busy
                        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(icon, color: cs.onPrimaryContainer),
                    const SizedBox(height: 6),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: cs.onPrimaryContainer),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        action(Icons.mic, AppI18n.t('Ask', 'اسأل'), () async {
          await VoiceAssistant.runQuickVoiceCommand(context, api: widget.api, device: widget.device);
          await _load();
        }),
        action(Icons.wb_twilight, AppI18n.t('Briefing', 'الملخص'), _briefingBusy ? null : _runBriefing,
            busy: _briefingBusy),
        action(Icons.flag, AppI18n.t('New goal', 'هدف جديد'), () async {
          await VoiceAssistant.runInteractiveGoalFlow(context, api: widget.api, device: widget.device);
          await _load();
        }),
        action(Icons.event, AppI18n.t('Calendar', 'التقويم'), () => widget.onOpenTab(3)),
      ],
    );
  }

  Widget _statTile(ColorScheme cs,
      {required IconData icon, required String value, required String label, VoidCallback? onTap}) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(icon, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    Text(label, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
