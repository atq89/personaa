import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/wake_word_bridge.dart';
import 'ui_kit.dart';

/// Settings panel for the hands-free "Hi Personaa" listener.
class WakeWordPanel extends StatefulWidget {
  const WakeWordPanel({super.key, required this.api, this.onChanged});
  final ApiClient api;
  final VoidCallback? onChanged;

  @override
  State<WakeWordPanel> createState() => _WakeWordPanelState();
}

class _WakeWordPanelState extends State<WakeWordPanel> {
  bool _enabled = false;
  bool _running = false;
  String _mode = 'bundled';
  String _sens = 'normal';
  String _locked = 'unlock';
  String _note = '';
  bool _hasProfile = false;
  bool _hasPpn = false;
  String _enrollState = 'idle';
  int _enrollPct = 0;
  String _enrollMsg = '';
  final _keyCtrl = TextEditingController();
  final _phraseCtrl = TextEditingController();
  Timer? _poll;
  Timer? _live;
  int _level = 0;
  int _lastWakeAt = 0;
  int _wakeCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
    // Refreshes the mic level bar while the built-in model is listening.
    _live = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_enabled && _running && _mode == 'bundled') _load();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _live?.cancel();
    _keyCtrl.dispose();
    _phraseCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final st = await WakeWordBridge.status();
    if (!mounted) return;
    setState(() {
      _mode = p.getString('wake_mode') ?? 'bundled';
      _sens = p.getString('wake_sens') ?? 'normal';
      _locked = p.getString('wake_locked') ?? 'unlock';
      _keyCtrl.text = p.getString('wake_pico') ?? '';
      _phraseCtrl.text = p.getString('wake_phrase') ?? '';
      _enabled = st['enabled'] == true;
      _running = st['running'] == true;
      _note = (st['note'] ?? '').toString();
      _level = (st['level'] as num?)?.toInt() ?? 0;
      _lastWakeAt = (st['lastWakeAt'] as num?)?.toInt() ?? 0;
      _wakeCount = (st['wakeCount'] as num?)?.toInt() ?? 0;
      _hasProfile = st['hasProfile'] == true;
      _hasPpn = st['hasPpn'] == true;
      _enrollState = (st['enrollState'] ?? 'idle').toString();
      _enrollPct = (st['enrollPercent'] as num?)?.toInt() ?? 0;
      _enrollMsg = (st['enrollMessage'] ?? '').toString();
    });
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('wake_mode', _mode);
    await p.setString('wake_sens', _sens);
    await p.setString('wake_locked', _locked);
    await p.setString('wake_pico', _keyCtrl.text.trim());
    await p.setString('wake_phrase', _phraseCtrl.text.trim());
    await WakeWordBridge.pushConfig(widget.api);
    widget.onChanged?.call();
  }

  Future<void> _toggle(bool on) async {
    await _save();
    if (on) {
      final ok = await WakeWordBridge.enable(widget.api);
      if (!ok && mounted) {
        Ui.toast(
          context,
          AppI18n.t('Allow the microphone to use the wake word.', 'اسمح بالميكروفون لاستخدام كلمة التنبيه.'),
        );
      }
    } else {
      await WakeWordBridge.disable();
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await _load();
  }

  Future<void> _changed() async {
    await _save();
    if (_enabled) await WakeWordBridge.restart(widget.api);
    await _load();
  }

  Future<void> _pickPpn() async {
    final r = await FilePicker.platform.pickFiles(withData: true);
    final bytes = r?.files.single.bytes;
    if (bytes == null) return;
    final ok = await WakeWordBridge.savePpn(bytes);
    if (mounted) {
      Ui.toast(context, ok ? AppI18n.t('Keyword file saved.', 'تم حفظ ملف الكلمة.') : AppI18n.t('Could not save the file.', 'تعذر حفظ الملف.'));
    }
    if (ok && _enabled && _mode == 'porcupine') await WakeWordBridge.restart(widget.api);
    await _load();
  }

  Future<void> _enroll() async {
    await _save();
    await WakeWordBridge.enrollStart();
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 1), (t) async {
      await _load();
      if (_enrollState != 'running') t.cancel();
    });
    await _load();
  }

  String _clock(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }

  Widget _dropdown(String label, String value, Map<String, String> items, ValueChanged<String> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: DropdownButtonFormField<String>(
        key: ValueKey('$label-$value'),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final e in items.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final needsKey = _mode == 'porcupine' || _locked == 'verify';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(AppI18n.t('Say "Hi Personaa" to talk hands-free', 'قل "هلا بيرسونا" للتحدث دون لمس الهاتف')),
          subtitle: Text(AppI18n.t(
            'Then ask for your summary, appointments or reminders and it answers by voice. Shows a permanent notification while listening.',
            'ثم اطلب الملخص أو المواعيد أو التذكيرات ويجيب بالصوت. يظهر إشعار دائم أثناء الاستماع.',
          )),
          value: _enabled,
          onChanged: (v) {
            setState(() => _enabled = v);
            _toggle(v);
          },
        ),
        if (_enabled)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              _running
                  ? AppI18n.t('Listening now.', 'يستمع الآن.')
                  : (_note.isNotEmpty
                      ? _note
                      : _mode == 'app'
                          ? AppI18n.t('Listens while the app is open.', 'يستمع أثناء فتح التطبيق.')
                          : AppI18n.t('Not running. Open the app once to restart it.', 'غير شغال. افتح التطبيق مرة لإعادة تشغيله.')),
              style: TextStyle(color: _running ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
            ),
          ),
        if (_enabled && _running && _mode == 'bundled')
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: _level / 100.0, minHeight: 6),
                const SizedBox(height: 4),
                Text(
                  _lastWakeAt > 0
                      ? AppI18n.t(
                          'Mic level. Last wake word at ${_clock(_lastWakeAt)} ($_wakeCount since start).',
                          'مستوى الميكروفون. آخر كلمة تنبيه ${_clock(_lastWakeAt)} ($_wakeCount منذ التشغيل).')
                      : AppI18n.t('Mic level: say "Hi Persona" and watch the bar move.', 'مستوى الميكروفون: قل "هاي بيرسونا" وراقب الشريط.'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        _dropdown(
          AppI18n.t('Wake word engine', 'محرك كلمة التنبيه'),
          _mode,
          {
            'bundled': AppI18n.t('Built-in offline model (default, free, English phrase)', 'نموذج مدمج دون إنترنت (افتراضي، مجاني، عبارة إنجليزية)'),
            'speech': AppI18n.t('Phone speech engine (no key, English or Arabic)', 'محرك الكلام في الهاتف (بدون مفتاح، إنجليزي أو عربي)'),
            'porcupine': AppI18n.t('Porcupine (low battery, paid key)', 'Porcupine (بطارية أقل، مفتاح مدفوع)'),
            'app': AppI18n.t('Only while the app is open', 'فقط أثناء فتح التطبيق'),
          },
          (v) {
            setState(() => _mode = v);
            _changed();
          },
        ),
        if (_mode == 'bundled') ...[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              AppI18n.t(
                'Listens for "Hi / Hello / Hey Personaa" fully on the phone with no key or internet. English only: for an Arabic phrase use the phone speech engine. If it triggers too often or misses you, change the sensitivity.',
                'يستمع لعبارة "Hi / Hello / Hey Personaa" بالكامل على الهاتف دون مفتاح أو إنترنت. إنجليزي فقط: للعبارة العربية استخدم محرك الكلام في الهاتف. إن كان يتفعّل كثيراً أو لا يلتقطك غيّر الحساسية.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          _dropdown(
            AppI18n.t('Sensitivity', 'الحساسية'),
            _sens,
            {
              'high': AppI18n.t('High (catches more, more false triggers)', 'عالية (يلتقط أكثر، تفعيل خاطئ أكثر)'),
              'normal': AppI18n.t('Normal', 'عادية'),
              'low': AppI18n.t('Low (fewer false triggers)', 'منخفضة (تفعيل خاطئ أقل)'),
            },
            (v) {
              setState(() => _sens = v);
              _changed();
            },
          ),
        ],
        if (_mode == 'porcupine')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              AppI18n.t(
                'Picovoice ended its free tier on 30 June 2026: Porcupine needs a valid paid AccessKey and a "Hi Personaa" .ppn file trained in the Picovoice Console. Without them it falls back to the phone speech engine.',
                'أنهت Picovoice الخطة المجانية في 30 يونيو 2026: يحتاج Porcupine مفتاح AccessKey مدفوعاً صالحاً وملف .ppn لعبارة "هلا بيرسونا" مدرّباً في Picovoice Console. بدونهما يعود لمحرك الكلام في الهاتف.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        _dropdown(
          AppI18n.t('When the phone is locked', 'عندما يكون الهاتف مقفلاً'),
          _locked,
          {
            'unlock': AppI18n.t('Ask me to unlock first (default)', 'اطلب مني فتح القفل أولاً (افتراضي)'),
            'speak': AppI18n.t('Answer without unlocking', 'أجب دون فتح القفل'),
            'verify': AppI18n.t('Answer only if my voice matches', 'أجب فقط إذا تطابق صوتي'),
          },
          (v) {
            setState(() => _locked = v);
            _changed();
          },
        ),
        if (_locked == 'speak')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              AppI18n.t(
                'Anyone near the phone can ask and hear your messages and appointments.',
                'أي شخص قرب الهاتف يمكنه السؤال وسماع رسائلك ومواعيدك.',
              ),
              style: const TextStyle(color: Color(0xFFEF6C00)),
            ),
          ),
        if (needsKey)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: TextField(
              controller: _keyCtrl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: AppI18n.t('Picovoice AccessKey', 'مفتاح Picovoice (AccessKey)'),
                helperText: AppI18n.t('Needed for Porcupine and for voice matching (Eagle).', 'مطلوب لـ Porcupine ولمطابقة الصوت (Eagle).'),
                helperMaxLines: 2,
              ),
              onSubmitted: (_) => _changed(),
              onEditingComplete: _changed,
            ),
          ),
        if (_mode == 'porcupine')
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(_hasPpn ? Icons.check_circle : Icons.error_outline,
                color: _hasPpn ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
            title: Text(AppI18n.t('Keyword file (.ppn)', 'ملف الكلمة (.ppn)')),
            trailing: TextButton(onPressed: _pickPpn, child: Text(AppI18n.t('Choose', 'اختيار'))),
          ),
        if (_locked == 'verify')
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(_hasProfile ? Icons.check_circle : Icons.error_outline,
                color: _hasProfile ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
            title: Text(AppI18n.t('My voice profile', 'بصمة صوتي')),
            subtitle: Text(
              _enrollState == 'running'
                  ? AppI18n.t('Keep talking naturally… $_enrollPct%', 'استمر بالكلام بشكل طبيعي… $_enrollPct%')
                  : _enrollState == 'error' && _enrollMsg.isNotEmpty
                      ? _enrollMsg
                      : _hasProfile
                          ? AppI18n.t('Saved. If it cannot match, it asks you to unlock.', 'محفوظة. إن لم تتطابق يطلب منك فتح القفل.')
                          : AppI18n.t('Not recorded yet. Without it, it asks you to unlock.', 'لم تُسجّل بعد. بدونها يطلب منك فتح القفل.'),
            ),
            trailing: Wrap(
              spacing: 4,
              children: [
                TextButton(
                  onPressed: _enrollState == 'running' ? null : _enroll,
                  child: Text(AppI18n.t('Record', 'تسجيل')),
                ),
                if (_hasProfile)
                  TextButton(
                    onPressed: () async {
                      await WakeWordBridge.enrollClear();
                      await _load();
                    },
                    child: Text(AppI18n.t('Remove', 'حذف')),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: TextField(
            controller: _phraseCtrl,
            decoration: InputDecoration(
              labelText: AppI18n.t('Extra wake phrase (optional)', 'عبارة تنبيه إضافية (اختياري)'),
              helperText: AppI18n.t('"Hi/Hello/Hey Personaa" and "هلا/مرحبا بيرسونا" always work.', '"Hi/Hello/Hey Personaa" و"هلا/مرحبا بيرسونا" تعمل دائماً.'),
              helperMaxLines: 2,
            ),
            onSubmitted: (_) => _changed(),
            onEditingComplete: _changed,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            AppI18n.t(
              'Tips: set battery to "Unrestricted" for Personaa so Android keeps it listening. Some phones beep each time the speech engine restarts. After a reboot, open the app once to restart listening.',
              'نصائح: اجعل البطارية "غير مقيدة" لبيرسونا ليبقى يستمع. بعض الهواتف تُصدر نغمة عند كل إعادة تشغيل لمحرك الكلام. بعد إعادة تشغيل الهاتف افتح التطبيق مرة لإعادة الاستماع.',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}
