import 'package:material_ui/material_ui.dart';
import '../services/app_i18n.dart';
import '../services/background_bridge.dart';

/// Settings panel: keep Personaa working after the app is closed and choose what it may notify about.
class BackgroundPanel extends StatefulWidget {
  const BackgroundPanel({super.key});

  @override
  State<BackgroundPanel> createState() => _BackgroundPanelState();
}

class _BackgroundPanelState extends State<BackgroundPanel> with WidgetsBindingObserver {
  BackgroundStatus _st = const BackgroundStatus();
  bool _critical = true;
  bool _tips = true;
  bool _docs = true;
  bool _appts = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the Android battery screen: show the new state.
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final st = await BackgroundBridge.status();
    final c = await BackgroundBridge.getFlag(BgOptions.prefCritical);
    final t = await BackgroundBridge.getFlag(BgOptions.prefTips);
    final d = await BackgroundBridge.getFlag(BgOptions.prefDocs);
    final a = await BackgroundBridge.getFlag(BgOptions.prefAppts);
    if (!mounted) return;
    setState(() {
      _st = st;
      _critical = c;
      _tips = t;
      _docs = d;
      _appts = a;
    });
  }

  Future<void> _toggleMaster(bool on) async {
    setState(() => _busy = true);
    await BackgroundBridge.setEnabled(on);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _flag(String key, bool v, void Function(bool) apply) async {
    setState(() => apply(v));
    await BackgroundBridge.setFlag(key, v);
  }

  @override
  Widget build(BuildContext context) {
    if (!_st.supported) {
      return Text(AppI18n.t('Background mode is available on the Android app.', 'وضع الخلفية متاح في تطبيق أندرويد.'));
    }
    final on = _st.enabled;
    final status = !on
        ? AppI18n.t('Off: alerts and sync pause when you close the app.', 'متوقف: تتوقف التنبيهات والمزامنة عند إغلاق التطبيق.')
        : _st.running
            ? AppI18n.t('Running: you can close the app (Back or swipe).', 'يعمل: يمكنك إغلاق التطبيق (رجوع أو سحب).')
            : AppI18n.t('On, starting… open this screen again in a moment.', 'مفعّل، جارٍ التشغيل… افتح هذه الشاشة بعد قليل.');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(AppI18n.t('Keep working when the app is closed', 'استمر في العمل عند إغلاق التطبيق')),
          subtitle: Text('$status\n${AppI18n.t('Shows a small always-on notification. Needs your PC server to be on.', 'يعرض إشعاراً صغيراً دائماً. يحتاج أن يكون خادم الكمبيوتر يعمل.')}'),
          isThreeLine: true,
          value: on,
          onChanged: _busy ? null : _toggleMaster,
        ),
        if (on) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(_st.batteryExempt ? Icons.battery_charging_full : Icons.battery_alert),
            title: Text(_st.batteryExempt
                ? AppI18n.t('Battery: not restricted', 'البطارية: بلا قيود')
                : AppI18n.t('Battery: Android may stop Personaa', 'البطارية: قد يوقف أندرويد بيرسونا')),
            subtitle: Text(_st.batteryExempt
                ? AppI18n.t('Good. Personaa can keep checking in the background.', 'جيد. يمكن لبيرسونا المتابعة في الخلفية.')
                : AppI18n.t('Allow "unrestricted" so the phone does not kill it. Samsung/Xiaomi/Huawei also have an "auto-start" or "sleeping apps" list: keep Personaa out of it.',
                    'اسمح بخيار «بلا قيود» حتى لا يوقفه الهاتف. في سامسونج/شاومي/هواوي توجد قائمة «التشغيل التلقائي» أو «التطبيقات النائمة»: أبقِ بيرسونا خارجها.')),
            trailing: _st.batteryExempt
                ? null
                : TextButton(
                    onPressed: () async {
                      await BackgroundBridge.requestBatteryExemption();
                    },
                    child: Text(AppI18n.t('Allow', 'سماح')),
                  ),
          ),
          const Divider(),
          Text(AppI18n.t('Notify me while the app is closed about:', 'أنبّهني عند إغلاق التطبيق بخصوص:'), style: Theme.of(context).textTheme.titleSmall),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(AppI18n.t('Critical actions I must take', 'إجراءات حرجة يجب عليّ اتخاذها')),
            value: _critical,
            onChanged: (v) => _flag(BgOptions.prefCritical, v, (x) => _critical = x),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(AppI18n.t('Smart tips and suggestions', 'نصائح واقتراحات ذكية')),
            value: _tips,
            onChanged: (v) => _flag(BgOptions.prefTips, v, (x) => _tips = x),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(AppI18n.t('A document on the PC is ready', 'مستند على الكمبيوتر أصبح جاهزاً')),
            value: _docs,
            onChanged: (v) => _flag(BgOptions.prefDocs, v, (x) => _docs = x),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(AppI18n.t('Appointments and reminders', 'المواعيد والتذكيرات')),
            subtitle: Text(AppI18n.t('Missed calls and captured messages are always processed.', 'المكالمات الفائتة والرسائل الملتقطة تُعالج دائماً.')),
            value: _appts,
            onChanged: (v) => _flag(BgOptions.prefAppts, v, (x) => _appts = x),
          ),
        ],
      ],
    );
  }
}
