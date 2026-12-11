import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';

class GoalsScreen extends StatefulWidget {
  final ApiClient api;

  const GoalsScreen({super.key, required this.api});

  @override
  State<GoalsScreen> createState() => _GoalsScreenState();
}

class _GoalsScreenState extends State<GoalsScreen> {
  List<LifeGoal> _goals = [];
  bool _loading = true;
  String? _error;
  String _horizonFilter = 'all';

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
      final list = await widget.api.fetchGoals();
      if (!mounted) return;
      setState(() {
        _goals = list;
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

  Future<void> _showAddDialog() async {
    final titleCtrl = TextEditingController();
    final targetCtrl = TextEditingController();
    final reminderCtrl = TextEditingController(text: '09:00');
    String category = 'health';
    String priority = 'serious';
    String horizon = 'lifetime';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('New Goal'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Goal (e.g. Run 5km, Read 12 books)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: horizon,
                  decoration: const InputDecoration(
                    labelText: 'Goal Timeline',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'daily', child: Text('Daily Timeline')),
                    DropdownMenuItem(value: 'weekly', child: Text('Weekly Timeline')),
                    DropdownMenuItem(value: 'monthly', child: Text('Monthly Timeline')),
                    DropdownMenuItem(value: 'yearly', child: Text('Yearly Timeline')),
                    DropdownMenuItem(value: 'lifetime', child: Text('Life Goal (Long-Term)')),
                  ],
                  onChanged: (v) => setLocal(() => horizon = v ?? 'lifetime'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: category,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'health', child: Text('Health & Fitness')),
                    DropdownMenuItem(value: 'career', child: Text('Career & Learning')),
                    DropdownMenuItem(value: 'finance', child: Text('Finance')),
                    DropdownMenuItem(value: 'personal', child: Text('Personal')),
                  ],
                  onChanged: (v) => setLocal(() => category = v ?? 'personal'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: priority,
                  decoration: const InputDecoration(
                    labelText: 'Goal Level / Priority',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'critical', child: Text('Critical (Must Do)')),
                    DropdownMenuItem(value: 'serious', child: Text('Serious (High Focus)')),
                    DropdownMenuItem(value: 'good_to_do', child: Text('Good to Do')),
                    DropdownMenuItem(value: 'fun', child: Text('Fun & Joy')),
                  ],
                  onChanged: (v) => setLocal(() => priority = v ?? 'serious'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: reminderCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Daily Reminder (HH:MM)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: targetCtrl,
                  readOnly: true,
                  onTap: () async {
                    final now = DateTime.now();
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: now.add(const Duration(days: 7)),
                      firstDate: now,
                      lastDate: DateTime(now.year + 20),
                    );
                    if (picked != null) {
                      targetCtrl.text = picked.toIso8601String().substring(0, 10);
                    }
                  },
                  decoration: const InputDecoration(
                    labelText: 'Target Date (tap to pick)',
                    suffixIcon: Icon(Icons.calendar_today),
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );

    if (ok != true || titleCtrl.text.trim().isEmpty) return;
    await widget.api.createGoal(
      title: titleCtrl.text.trim(),
      category: category,
      targetDate: targetCtrl.text.trim(),
      reminderHhmm: reminderCtrl.text.trim(),
      priority: priority,
      horizon: horizon,
    );
    await _load();
  }

  String _dueLabel(LifeGoal g) {
    final base = g.horizon == 'lifetime' ? 'Life Goal' : '${g.horizon.toUpperCase()} Timeline';
    if (g.targetDate.isEmpty) return base;
    final dt = DateTime.tryParse(g.targetDate);
    if (dt == null) return '$base • Due ${g.targetDate}';
    final days = dt.difference(DateTime.now()).inDays;
    final countdown = days < 0 ? 'Overdue ${-days}d' : '${days}d left';
    return '$base • ${g.targetDate} ($countdown)';
  }

  Color _priorityColor(String priority) {
    switch (priority) {
      case 'critical':
        return const Color(0xFFFFCDD2);
      case 'serious':
        return const Color(0xFFFFE0B2);
      case 'fun':
        return const Color(0xFFC8E6C9);
      default:
        return const Color(0xFFBBDEFB);
    }
  }

  IconData _categoryIcon(String category) {
    switch (category) {
      case 'health':
        return Icons.fitness_center;
      case 'career':
        return Icons.school;
      case 'finance':
        return Icons.savings;
      default:
        return Icons.flag;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _horizonFilter == 'all'
        ? _goals
        : _goals.where((g) => g.horizon == _horizonFilter).toList();
    return Scaffold(
      body: Column(
        children: [
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                for (final entry in [
                  ('all', AppI18n.t('All', 'الكل')),
                  ('daily', AppI18n.t('Daily', 'يومي')),
                  ('weekly', AppI18n.t('Weekly', 'أسبوعي')),
                  ('monthly', AppI18n.t('Monthly', 'شهري')),
                  ('yearly', AppI18n.t('Yearly', 'سنوي')),
                  ('lifetime', AppI18n.t('Life Goals', 'أهداف الحياة')),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(entry.$2),
                      selected: _horizonFilter == entry.$1,
                      onSelected: (_) =>
                          setState(() => _horizonFilter = entry.$1),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            ElevatedButton(
                                onPressed: _load, child: const Text('Retry')),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: filtered.isEmpty
                            ? ListView(
                                children: const [
                                  Padding(
                                    padding: EdgeInsets.all(32),
                                    child: Center(
                                      child: Text(
                                        'No goals in this view yet.\nTap + to set a timeline or life goal with smart tips.',
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.all(12),
                                itemCount: filtered.length,
                                itemBuilder: (ctx, i) {
                                  final g = filtered[i];
                            return Card(
                              margin: const EdgeInsets.only(bottom: 12),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        CircleAvatar(
                                          backgroundColor: cs.primaryContainer,
                                          child: Icon(_categoryIcon(g.category), color: cs.primary),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      g.title,
                                                      style: Theme.of(context).textTheme.titleMedium,
                                                    ),
                                                  ),
                                                  Chip(
                                                    backgroundColor: _priorityColor(g.priority),
                                                    label: Text(
                                                      g.priority.replaceAll('_', ' ').toUpperCase(),
                                                      style: const TextStyle(fontSize: 11),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              Text(
                                                '${_dueLabel(g)}  •  Reminder ${g.reminderHhmm}',
                                                style: Theme.of(context).textTheme.bodySmall,
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.delete_outline),
                                          onPressed: () async {
                                            await widget.api.deleteGoal(g.id);
                                            await _load();
                                          },
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Slider(
                                            value: g.progressPct.toDouble(),
                                            min: 0,
                                            max: 100,
                                            divisions: 20,
                                            label: '${g.progressPct}%',
                                            onChanged: (v) async {
                                              await widget.api.updateGoalProgress(g.id, v.round());
                                              await _load();
                                            },
                                          ),
                                        ),
                                        Text(
                                          '${g.progressPct}%',
                                          style: const TextStyle(fontWeight: FontWeight.bold),
                                        ),
                                      ],
                                    ),
                                    if (g.lastTip.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(
                                          color: cs.secondaryContainer.withValues(alpha: 0.55),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: Text('Smart Tip: ${g.lastTip}'),
                                      ),
                                    ],
                                    const SizedBox(height: 8),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton.icon(
                                        onPressed: () async {
                                          await widget.api.coachGoal(g.id);
                                          await _load();
                                        },
                                        icon: const Icon(Icons.auto_awesome, size: 18),
                                        label: const Text('New Smart Tip'),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddDialog,
        icon: const Icon(Icons.add),
        label: Text(AppI18n.t('Add Goal', 'إضافة هدف')),
      ),
    );
  }
}
