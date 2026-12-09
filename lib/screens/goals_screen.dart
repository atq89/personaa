import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';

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

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('New Life Goal'),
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
                  decoration: const InputDecoration(
                    labelText: 'Target Date (optional, YYYY-MM-DD)',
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
    );
    await _load();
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
              : RefreshIndicator(
                  onRefresh: _load,
                  child: _goals.isEmpty
                      ? ListView(
                          children: const [
                            Padding(
                              padding: EdgeInsets.all(32),
                              child: Center(
                                child: Text(
                                  'No life goals yet.\nTap + to set a goal and get smart daily tips & reminders.',
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ),
                          ],
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(12),
                          itemCount: _goals.length,
                          itemBuilder: (ctx, i) {
                            final g = _goals[i];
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
                                              Text(
                                                g.title,
                                                style: Theme.of(context).textTheme.titleMedium,
                                              ),
                                              Text(
                                                'Reminder: ${g.reminderHhmm}  •  ${g.status.toUpperCase()}',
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
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddDialog,
        icon: const Icon(Icons.add),
        label: const Text('Add Goal'),
      ),
    );
  }
}
