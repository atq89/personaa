import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/auto_sync_service.dart';
import '../services/device_bridge.dart';

class CalendarScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge device;
  final AutoSyncService? sync;

  const CalendarScreen({
    super.key,
    required this.api,
    required this.device,
    this.sync,
  });

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  List<AppointmentEntry> _events = [];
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
      final list = await widget.api.fetchAppointments();
      if (!mounted) return;
      setState(() {
        _events = list;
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

  Future<void> _syncCalendar() async {
    setState(() => _loading = true);
    await widget.sync?.syncNow();
    await _load();
  }

  Future<void> _showAddDialog() async {
    final now = DateTime.now().add(const Duration(hours: 1));
    final defaultStart =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}T${now.hour.toString().padLeft(2, '0')}:00';
    final titleCtrl = TextEditingController();
    final personCtrl = TextEditingController();
    final startCtrl = TextEditingController(text: defaultStart);
    int durationMins = 30;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Add Appointment & Auto-Reminder'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Title (e.g. Client Meeting)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: personCtrl,
                  decoration: const InputDecoration(
                    labelText: 'With Person (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: startCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Start (YYYY-MM-DDTHH:MM)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  initialValue: durationMins,
                  decoration: const InputDecoration(
                    labelText: 'Duration',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 15, child: Text('15 minutes')),
                    DropdownMenuItem(value: 30, child: Text('30 minutes')),
                    DropdownMenuItem(value: 60, child: Text('1 hour')),
                  ],
                  onChanged: (v) => setLocal(() => durationMins = v ?? 30),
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
              child: const Text('Book & Sync'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || titleCtrl.text.trim().isEmpty) return;

    try {
      final appt = await widget.api.bookAppointment(
        title: titleCtrl.text.trim(),
        withPerson: personCtrl.text.trim(),
        startIso: startCtrl.text.trim(),
        durationMinutes: durationMins,
        source: 'manual',
      );
      final s = DateTime.tryParse(appt.startIso);
      final e = DateTime.tryParse(appt.endIso);
      if (s != null && e != null) {
        await widget.device.addEventToDeviceCalendar(
          title: appt.title,
          start: s,
          end: e,
          description: appt.withPerson.isNotEmpty
              ? 'With ${appt.withPerson} (Personaa Auto-Reminder: 15m & 5m)'
              : 'Personaa Auto-Reminder: 15m & 5m',
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Booked in App & Google/Device Calendar (15m & 5m auto-reminder ON)!'),
          ),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not book: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    AppI18n.t(
                      'App + Google/Device Calendar (auto voice alerts 15m & 5m before)',
                      'تقويم التطبيق وجوجل (تنبيهات صوتية قبل 15 و5 دقائق)',
                    ),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                ActionChip(
                  avatar: const Icon(Icons.sync, size: 16),
                  label: Text(AppI18n.t('Sync', 'مزامنة')),
                  onPressed: _syncCalendar,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, textAlign: TextAlign.center))
                    : _events.isEmpty
                        ? RefreshIndicator(
                            onRefresh: _syncCalendar,
                            child: ListView(
                              children: const [
                                Padding(
                                  padding: EdgeInsets.all(32),
                                  child: Center(
                                    child: Text(
                                      'No appointments yet.\nTap "Sync" to pull Google/Device Calendar or tap "+ Add Event" below.',
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _syncCalendar,
                            child: ListView.builder(
                              padding: const EdgeInsets.only(bottom: 84),
                              itemCount: _events.length,
                              itemBuilder: (ctx, i) {
                                final ev = _events[i];
                                final sourceLabel = ev.source == 'device_calendar'
                                    ? 'Google/Device'
                                    : (ev.source == 'ai_call' || ev.source == 'twilio_ai')
                                        ? 'AI Booked'
                                        : 'Manual';
                                return Card(
                                  margin: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 6),
                                  child: ListTile(
                                    leading: const Icon(Icons.event),
                                    title: Text(ev.title),
                                    subtitle: Text(
                                      '${ev.startIso.replaceFirst('T', ' ')} -> ${ev.endIso.length >= 16 ? ev.endIso.substring(11, 16) : ev.endIso}'
                                      '${ev.withPerson.isNotEmpty ? '\nWith: ${ev.withPerson}' : ''}'
                                      '\nAuto-reminder: 15m & 5m before',
                                    ),
                                    isThreeLine: true,
                                    trailing: Chip(label: Text(sourceLabel)),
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
        label: Text(AppI18n.t('Add Event', 'إضافة موعد')),
      ),
    );
  }
}
