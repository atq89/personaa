import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/auto_sync_service.dart';
import '../services/device_bridge.dart';
import '../services/voice_assistant.dart';
import '../widgets/ui_kit.dart';

class GoalsScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge? device;
  final AutoSyncService? sync;

  const GoalsScreen({super.key, required this.api, this.device, this.sync});

  @override
  State<GoalsScreen> createState() => _GoalsScreenState();
}

class _GoalsScreenState extends State<GoalsScreen> {
  List<LifeGoal> _goals = [];
  bool _loading = true;
  String? _error;
  String _horizonFilter = 'all';
  final Map<int, double> _dragging = {};
  final Set<int> _tipBusy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (showSpinner) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await widget.api.fetchGoals();
      if (!mounted) return;
      setState(() {
        _goals = list;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = Ui.err(e);
        _loading = false;
      });
    }
  }

  Future<void> _showAddDialog() async {
    final titleCtrl = TextEditingController();
    String target = '';
    String reminder = '09:00';
    String category = 'health';
    String priority = 'serious';
    String horizon = 'lifetime';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(AppI18n.t('New goal', 'هدف جديد')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: titleCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: AppI18n.t('Goal (e.g. Run 5 km, Read 12 books)', 'الهدف (مثال: جري 5 كم)'),
                  ),
                ),
                const SizedBox(height: 12),
                Text(AppI18n.t('Timeline', 'الإطار الزمني'), style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final h in const ['daily', 'weekly', 'monthly', 'yearly', 'lifetime'])
                      ChoiceChip(
                        label: Text(Ui.horizonLabel(h)),
                        selected: horizon == h,
                        onSelected: (_) => setLocal(() => horizon = h),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(AppI18n.t('Category', 'التصنيف'), style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final c in const ['health', 'career', 'finance', 'personal'])
                      ChoiceChip(
                        avatar: Icon(Ui.categoryIcon(c), size: 16),
                        label: Text(Ui.categoryLabel(c)),
                        selected: category == c,
                        onSelected: (_) => setLocal(() => category = c),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(AppI18n.t('Importance', 'الأهمية'), style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in const ['critical', 'serious', 'good_to_do', 'fun'])
                      ChoiceChip(
                        label: Text(Ui.goalPriorityLabel(p)),
                        selected: priority == p,
                        onSelected: (_) => setLocal(() => priority = p),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.alarm, size: 18),
                        label: Text(reminder),
                        onPressed: () async {
                          final t = await Ui.pickTime(ctx, reminder);
                          if (t != null) setLocal(() => reminder = t);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.event, size: 18),
                        label: Text(target.isEmpty ? AppI18n.t('Target date', 'التاريخ المستهدف') : target),
                        onPressed: () async {
                          final now = DateTime.now();
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: now.add(const Duration(days: 30)),
                            firstDate: now,
                            lastDate: DateTime(now.year + 20),
                          );
                          if (picked != null) {
                            setLocal(() => target = picked.toIso8601String().substring(0, 10));
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(AppI18n.t('Cancel', 'إلغاء')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(AppI18n.t('Create', 'إنشاء')),
            ),
          ],
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    Future.delayed(const Duration(milliseconds: 400), titleCtrl.dispose);
    if (ok != true || title.isEmpty) return;
    try {
      await widget.api.createGoal(
        title: title,
        category: category,
        targetDate: target,
        reminderHhmm: reminder,
        priority: priority,
        horizon: horizon,
      );
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) Ui.toast(context, AppI18n.t('Could not create goal: ${Ui.err(e)}', 'تعذر إنشاء الهدف: ${Ui.err(e)}'));
    }
  }

  Future<void> _commitProgress(LifeGoal g, int pct) async {
    try {
      final updated = await widget.api.updateGoalProgress(g.id, pct);
      if (!mounted) return;
      setState(() {
        _dragging.remove(g.id);
        _goals = [for (final x in _goals) x.id == g.id ? updated : x];
      });
      if (pct >= 100 && g.progressPct < 100) {
        Ui.toast(context, AppI18n.t('Goal completed — well done! 🎉', 'تم إنجاز الهدف — أحسنت! 🎉'));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _dragging.remove(g.id));
      Ui.toast(context, Ui.err(e));
    }
  }

  Future<void> _newTip(LifeGoal g) async {
    setState(() => _tipBusy.add(g.id));
    try {
      final updated = await widget.api.coachGoal(g.id);
      if (!mounted) return;
      setState(() => _goals = [for (final x in _goals) x.id == g.id ? updated : x]);
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    } finally {
      if (mounted) setState(() => _tipBusy.remove(g.id));
    }
  }

  Future<void> _delete(LifeGoal g) async {
    final ok = await Ui.confirm(
      context,
      title: AppI18n.t('Delete "${g.title}"?', 'حذف "${g.title}"؟'),
      message: AppI18n.t('Its daily reminder will stop too.', 'سيتوقف تذكيره اليومي أيضاً.'),
      confirmLabel: AppI18n.t('Delete', 'حذف'),
      destructive: true,
    );
    if (!ok) return;
    try {
      await widget.api.deleteGoal(g.id);
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    }
  }

  String _dueLabel(LifeGoal g) {
    if (g.targetDate.isEmpty) return '';
    final dt = DateTime.tryParse(g.targetDate);
    if (dt == null) return g.targetDate;
    final days = dt.difference(DateTime.now()).inDays;
    return days < 0
        ? AppI18n.t('Overdue ${-days}d', 'متأخر ${-days} يوم')
        : AppI18n.t('${days}d left', 'متبقي $days يوم');
  }

  Widget _goalCard(LifeGoal g) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final pct = _dragging[g.id] ?? g.progressPct.toDouble();
    final done = g.status == 'completed';
    final due = _dueLabel(g);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: cs.primaryContainer,
                    child: Icon(done ? Icons.emoji_events : Ui.categoryIcon(g.category), color: cs.onPrimaryContainer),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          g.title,
                          style: tt.titleMedium?.copyWith(
                            decoration: done ? TextDecoration.lineThrough : null,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            Pill(Ui.goalPriorityLabel(g.priority), color: Ui.goalPriorityColor(g.priority)),
                            Pill(Ui.horizonLabel(g.horizon), color: cs.primary),
                            Pill(g.reminderHhmm, color: cs.outline, icon: Icons.alarm),
                            if (due.isNotEmpty) Pill(due, color: cs.tertiary, icon: Icons.event),
                          ],
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'delete') _delete(g);
                      if (v == 'done') _commitProgress(g, 100);
                      if (v == 'tip') _newTip(g);
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'tip', child: Text(AppI18n.t('New smart tip', 'نصيحة جديدة'))),
                      if (!done) PopupMenuItem(value: 'done', child: Text(AppI18n.t('Mark complete', 'تعليم كمكتمل'))),
                      PopupMenuItem(value: 'delete', child: Text(AppI18n.t('Delete', 'حذف'))),
                    ],
                  ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: pct.clamp(0, 100).toDouble(),
                      min: 0,
                      max: 100,
                      divisions: 20,
                      label: '${pct.round()}%',
                      onChanged: (v) => setState(() => _dragging[g.id] = v),
                      onChangeEnd: (v) => _commitProgress(g, v.round()),
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    child: Text('${pct.round()}%', style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
              if (g.lastTip.isNotEmpty || _tipBusy.contains(g.id))
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: cs.secondaryContainer.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: _tipBusy.contains(g.id)
                        ? const LinearProgressIndicator()
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.auto_awesome, size: 16, color: cs.onSecondaryContainer),
                              const SizedBox(width: 8),
                              Expanded(child: Text(g.lastTip)),
                            ],
                          ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _horizonFilter == 'all'
        ? _goals
        : _goals.where((g) => g.horizon == _horizonFilter).toList();
    final active = _goals.where((g) => g.status != 'completed').toList();
    final avg = active.isEmpty ? 0 : (active.map((g) => g.progressPct).reduce((a, b) => a + b) / active.length).round();

    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = ErrorState(message: _error!, onRetry: _load);
    } else {
      body = RefreshIndicator(
        onRefresh: () => _load(showSpinner: false),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 96),
          children: [
            if (_goals.isNotEmpty)
              Card(
                color: cs.primaryContainer.withValues(alpha: 0.5),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 54,
                        height: 54,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            CircularProgressIndicator(value: avg / 100, strokeWidth: 6),
                            Text('$avg%', style: const TextStyle(fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          AppI18n.t(
                            '${active.length} active · ${_goals.length - active.length} completed\nAverage progress across active goals',
                            '${active.length} نشط · ${_goals.length - active.length} مكتمل\nمتوسط التقدم في الأهداف النشطة',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            SizedBox(
              height: 52,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (final h in const ['all', 'daily', 'weekly', 'monthly', 'yearly', 'lifetime'])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(h == 'all' ? AppI18n.t('All', 'الكل') : Ui.horizonLabel(h)),
                        selected: _horizonFilter == h,
                        onSelected: (_) => setState(() => _horizonFilter = h),
                      ),
                    ),
                ],
              ),
            ),
            if (filtered.isEmpty)
              EmptyState(
                icon: Icons.flag_outlined,
                title: AppI18n.t('No goals here yet', 'لا توجد أهداف هنا بعد'),
                message: AppI18n.t('Add a goal and Personaa will remind and coach you at the right times.',
                    'أضف هدفاً وسيذكرك بيرسونا وينصحك في الأوقات المناسبة.'),
                action: widget.device == null
                    ? null
                    : OutlinedButton.icon(
                        icon: const Icon(Icons.mic),
                        label: Text(AppI18n.t('Set a goal by voice', 'حدد هدفاً بالصوت')),
                        onPressed: () async {
                          await VoiceAssistant.runInteractiveGoalFlow(
                            context,
                            api: widget.api,
                            device: widget.device!,
                          );
                          await _load(showSpinner: false);
                        },
                      ),
              )
            else
              for (final g in filtered) _goalCard(g),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'goals_fab',
        onPressed: _showAddDialog,
        icon: const Icon(Icons.add),
        label: Text(AppI18n.t('Add goal', 'إضافة هدف')),
      ),
    );
  }
}
