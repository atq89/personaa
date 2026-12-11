import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/auto_sync_service.dart';
import '../services/device_bridge.dart';
import '../widgets/ui_kit.dart';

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
  bool _showPast = false;
  String? _error;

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
      final list = await widget.api.fetchAppointments();
      if (!mounted) return;
      setState(() {
        _events = list;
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

  Future<void> _syncCalendar() async {
    await widget.sync?.syncNow();
    await _load(showSpinner: false);
  }

  Future<void> _showAddDialog() async {
    final base = DateTime.now().add(const Duration(hours: 1));
    DateTime start = DateTime(base.year, base.month, base.day, base.hour);
    final titleCtrl = TextEditingController();
    final personCtrl = TextEditingController();
    int durationMins = 30;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(AppI18n.t('New appointment', 'موعد جديد')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: AppI18n.t('Title (e.g. Client meeting)', 'العنوان (مثال: اجتماع عميل)'),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: personCtrl,
                  decoration: InputDecoration(
                    labelText: AppI18n.t('With (optional)', 'مع (اختياري)'),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.calendar_today, size: 18),
                        label: Text('${start.year}-${Ui.two(start.month)}-${Ui.two(start.day)}'),
                        onPressed: () async {
                          final now = DateTime.now();
                          final d = await showDatePicker(
                            context: ctx,
                            initialDate: start.isBefore(now) ? now : start,
                            firstDate: DateTime(now.year, now.month, now.day),
                            lastDate: DateTime(now.year + 3),
                          );
                          if (d != null) {
                            setLocal(() => start = DateTime(d.year, d.month, d.day, start.hour, start.minute));
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.schedule, size: 18),
                        label: Text('${Ui.two(start.hour)}:${Ui.two(start.minute)}'),
                        onPressed: () async {
                          final t = await Ui.pickTime(ctx, '${Ui.two(start.hour)}:${Ui.two(start.minute)}');
                          if (t != null) {
                            final tod = Ui.parseHhmm(t);
                            setLocal(() => start = DateTime(start.year, start.month, start.day, tod.hour, tod.minute));
                          }
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  initialValue: durationMins,
                  decoration: InputDecoration(labelText: AppI18n.t('Duration', 'المدة')),
                  items: [
                    for (final m in const [15, 30, 45, 60, 90, 120])
                      DropdownMenuItem(
                        value: m,
                        child: Text(m < 60
                            ? AppI18n.t('$m minutes', '$m دقيقة')
                            : AppI18n.t('${m / 60} h', '${m / 60} ساعة').replaceAll('.0', '')),
                      ),
                  ],
                  onChanged: (v) => setLocal(() => durationMins = v ?? 30),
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
              child: Text(AppI18n.t('Book', 'حجز')),
            ),
          ],
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    final person = personCtrl.text.trim();
    Future.delayed(const Duration(milliseconds: 400), () {
      titleCtrl.dispose();
      personCtrl.dispose();
    });
    if (ok != true || title.isEmpty) return;

    try {
      final appt = await widget.api.bookAppointment(
        title: title,
        withPerson: person,
        startIso: '${start.year}-${Ui.two(start.month)}-${Ui.two(start.day)}T${Ui.two(start.hour)}:${Ui.two(start.minute)}',
        durationMinutes: durationMins,
        source: 'manual',
      );
      final desc = appt.withPerson.isNotEmpty
          ? 'With ${appt.withPerson} (Personaa reminders: 15m & 5m)'
          : 'Personaa reminders: 15m & 5m';
      if (widget.sync != null) {
        await widget.sync!.pushAppointmentToDevice(appt, description: desc);
      } else {
        final s = DateTime.tryParse(appt.startIso);
        final e = DateTime.tryParse(appt.endIso);
        if (s != null && e != null) {
          await widget.device.addEventToDeviceCalendar(title: appt.title, start: s, end: e, description: desc);
        }
      }
      if (mounted) {
        Ui.toast(context, AppI18n.t('Booked — reminders 15 and 5 minutes before.', 'تم الحجز — تذكير قبل 15 و5 دقائق.'));
      }
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) Ui.toast(context, AppI18n.t('Could not book: ${Ui.err(e)}', 'تعذر الحجز: ${Ui.err(e)}'));
    }
  }

  Future<void> _delete(AppointmentEntry ev) async {
    final ok = await Ui.confirm(
      context,
      title: AppI18n.t('Delete "${ev.title}"?', 'حذف "${ev.title}"؟'),
      message: ev.source == 'device_calendar'
          ? AppI18n.t('Removed from Personaa only; it stays in your phone calendar.',
              'يُحذف من بيرسونا فقط ويبقى في تقويم الهاتف.')
          : AppI18n.t('Remove this appointment and its reminders from Personaa?', 'إزالة هذا الموعد وتذكيراته من بيرسونا؟'),
      confirmLabel: AppI18n.t('Delete', 'حذف'),
      destructive: true,
    );
    if (!ok) return;
    try {
      await widget.api.deleteAppointment(ev.id);
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    }
  }

  String _sourceLabel(String source) {
    if (source == 'device_calendar') return AppI18n.t('Phone calendar', 'تقويم الهاتف');
    if (source == 'ai_call' || source == 'twilio_ai') return AppI18n.t('AI booked', 'حجز ذكي');
    return AppI18n.t('Manual', 'يدوي');
  }

  Widget _eventTile(AppointmentEntry ev, {bool past = false}) {
    final cs = Theme.of(context).colorScheme;
    final start = DateTime.tryParse(ev.startIso);
    final end = DateTime.tryParse(ev.endIso);
    final time = start == null
        ? ev.startIso
        : '${Ui.two(start.hour)}:${Ui.two(start.minute)}${end != null ? ' – ${Ui.two(end.hour)}:${Ui.two(end.minute)}' : ''}';
    final now = DateTime.now();
    final live = start != null && end != null && !now.isBefore(start) && now.isBefore(end);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Card(
        child: ListTile(
          contentPadding: const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4),
          leading: Container(
            width: 52,
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
              color: (live ? const Color(0xFF2E7D32) : cs.primary).withValues(alpha: past ? 0.06 : 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(start == null ? '--' : '${start.day}',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18, color: past ? cs.outline : null)),
                Text(start == null ? '' : '${Ui.two(start.month)}/${start.year % 100}',
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ],
            ),
          ),
          title: Text(ev.title, style: TextStyle(color: past ? cs.outline : null)),
          subtitle: Text('$time${ev.withPerson.isNotEmpty ? ' · ${ev.withPerson}' : ''}\n${_sourceLabel(ev.source)}'),
          isThreeLine: true,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (live) Pill(AppI18n.t('Now', 'الآن'), color: const Color(0xFF2E7D32)),
              IconButton(
                tooltip: AppI18n.t('Delete', 'حذف'),
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _delete(ev),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final todayEnd = DateTime(now.year, now.month, now.day).add(const Duration(days: 1));
    final past = <AppointmentEntry>[];
    final today = <AppointmentEntry>[];
    final upcoming = <AppointmentEntry>[];
    for (final ev in _events) {
      final s = DateTime.tryParse(ev.startIso);
      final e = DateTime.tryParse(ev.endIso) ?? s;
      if (s == null || e == null) {
        upcoming.add(ev);
      } else if (e.isBefore(now)) {
        past.add(ev);
      } else if (s.isBefore(todayEnd)) {
        today.add(ev);
      } else {
        upcoming.add(ev);
      }
    }
    past.sort((a, b) => b.startIso.compareTo(a.startIso));

    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = ErrorState(message: _error!, onRetry: _load);
    } else {
      body = RefreshIndicator(
        onRefresh: _syncCalendar,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Row(
                children: [
                  Icon(Icons.notifications_active_outlined, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      AppI18n.t('Spoken alerts 15 and 5 minutes before · synced with your phone calendar',
                          'تنبيه صوتي قبل 15 و5 دقائق · متزامن مع تقويم الهاتف'),
                      style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
            if (_events.isEmpty)
              EmptyState(
                icon: Icons.event_available_outlined,
                title: AppI18n.t('No appointments yet', 'لا توجد مواعيد بعد'),
                message: AppI18n.t('Pull down to import your phone calendar, or add one.',
                    'اسحب للأسفل لاستيراد تقويم الهاتف، أو أضف موعداً.'),
              ),
            if (today.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: SectionTitle(AppI18n.t('Today', 'اليوم')),
              ),
              for (final ev in today) _eventTile(ev),
            ],
            if (upcoming.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: SectionTitle(AppI18n.t('Upcoming', 'القادمة')),
              ),
              for (final ev in upcoming) _eventTile(ev),
            ],
            if (past.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: SectionTitle(
                  AppI18n.t('Past (${past.length})', 'السابقة (${past.length})'),
                  trailing: TextButton(
                    onPressed: () => setState(() => _showPast = !_showPast),
                    child: Text(_showPast ? AppI18n.t('Hide', 'إخفاء') : AppI18n.t('Show', 'إظهار')),
                  ),
                ),
              ),
            if (_showPast)
              for (final ev in past.take(50)) _eventTile(ev, past: true),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'calendar_fab',
        onPressed: _showAddDialog,
        icon: const Icon(Icons.add),
        label: Text(AppI18n.t('Add', 'إضافة')),
      ),
    );
  }
}
