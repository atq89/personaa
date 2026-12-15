import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/auto_sync_service.dart';
import '../services/device_bridge.dart';
import '../services/dialogue_bridge.dart';
import '../services/voice_assistant.dart';
import '../services/voice_service.dart';
import '../services/wake_word_bridge.dart';
import '../widgets/call_transcripts_panel.dart';
import '../widgets/background_panel.dart';
import '../widgets/documents_panel.dart';
import '../widgets/ui_kit.dart';
import '../widgets/wake_word_panel.dart';
import 'setup_wizard_screen.dart';

/// Settings, grouped into short sections. Opened from the gear in the top bar.
class SettingsScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge device;
  final AutoSyncService? sync;

  const SettingsScreen({
    super.key,
    required this.api,
    required this.device,
    this.sync,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  static const MethodChannel _native = MethodChannel('personal_assistant/notifications');

  final _nameCtrl = TextEditingController();
  final _aliasesCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _cityCtrl = TextEditingController(text: 'Riyadh');
  final _countryCtrl = TextEditingController(text: 'Saudi Arabia');
  final _backendCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  final _confidentialCtrl = TextEditingController();
  final _voicePhraseCtrl = TextEditingController();
  final _geminiCtrl = TextEditingController();
  final _openAiCtrl = TextEditingController();
  final _emailUserCtrl = TextEditingController();
  final _emailPassCtrl = TextEditingController();
  final _emailImapCtrl = TextEditingController();
  final _emailSmtpCtrl = TextEditingController();
  final _haUrlCtrl = TextEditingController();
  final _haTokenCtrl = TextEditingController();
  final _twilioSidCtrl = TextEditingController();
  final _twilioTokenCtrl = TextEditingController();
  final _twilioNumCtrl = TextEditingController();
  String _sleepStart = '23:00';
  String _sleepEnd = '07:00';
  bool _autoAnswer = true;
  bool _autoReplyEmails = false;
  bool _autoReplyMessages = false;
  bool _appLockEnabled = true;
  bool _piiMaskingEnabled = true;
  bool _voiceEnabled = true;
  bool _quietHours = true;
  bool _notifAccessEnabled = false;
  bool _screeningEnabled = false;
  bool _vaExact = true;
  bool _vaBattery = true;
  String _dataSaver = 'off'; // off | allowed | restricted
  bool _arEnabled = false;
  String _dialogueMode = 'auto'; // auto | ask | off
  bool _arAccessibility = false;
  bool _arCallLog = false;
  bool _arSms = false;
  bool _arWhatsapp = true;
  final _arMessageCtrl = TextEditingController();
  bool _geminiSet = false;
  bool _openaiSet = false;
  bool _emailSet = false;
  bool _twilioSet = false;
  bool _haSet = false;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;
  String? _serverMsg;
  String? _geminiMsg;
  String _openAiVoice = 'nova';
  String _voiceEngine = 'pc'; // pc | openai | phone
  String _kokoroVoice = 'af_heart';
  String _speechLang = '';
  String _sttEngine = 'phone'; // speech-to-text: phone | pc (Whisper)
  String _assistantStyle = 'mate';
  List<Map<String, String>> _kokoroVoices = [];
  Map<String, bool> _perms = {};

  @override
  void initState() {
    super.initState();
    _backendCtrl.text = widget.api.baseUrl;
    _tokenCtrl.text = widget.api.apiToken;
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  /// Coming back from an Android settings page: re-check battery and Data Saver so the tick updates.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshKeepAlive();
  }

  Future<void> _refreshKeepAlive() async {
    var battery = true;
    var saver = 'off';
    try {
      final st = await _native.invokeMapMethod<String, dynamic>('getVoiceAlarmStatus');
      battery = st?['ignoringBattery'] != false;
      saver = (await _native.invokeMethod<String>('dataSaverStatus')) ?? 'off';
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _vaBattery = battery;
      _dataSaver = saver;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final c in [
      _nameCtrl, _aliasesCtrl, _emailCtrl, _phoneCtrl, _cityCtrl, _countryCtrl, _backendCtrl, _tokenCtrl,
      _confidentialCtrl, _voicePhraseCtrl, _geminiCtrl, _openAiCtrl, _emailUserCtrl, _emailPassCtrl,
      _emailImapCtrl, _emailSmtpCtrl, _haUrlCtrl, _haTokenCtrl, _twilioSidCtrl, _twilioTokenCtrl,
      _twilioNumCtrl, _arMessageCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      _haUrlCtrl.text = prefs.getString('home_assistant_url') ?? '';
      final haToken = await widget.api.local.vault.readSecret('home_assistant_token');
      final voiceOn = await VoiceService.isEnabled();
      final quiet = await AutoSyncService.isQuietHoursEnabled();
      final openAiVoice = await VoiceService.getOpenAiVoice();
      final savedEngine = await VoiceService.getEngine();
      final dialogueMode = await DialogueBridge.mode();
      final voicePhrase = await VoiceAssistant.getPassphrase();
      final speechLang = (prefs.getString('speech_lang') ?? '').trim();
      final sttEngineSaved = (prefs.getString('stt_engine') ?? 'phone').trim();
      bool notifOk = false;
      try {
        notifOk = await _native.invokeMethod<bool>('isNotificationAccessEnabled') ?? false;
      } catch (_) {}
      final screening = await widget.device.isCallScreeningEnabled();
      final ar = await widget.device.getAutoReplyConfig();
      var vaExact = true;
      var vaBattery = true;
      try {
        final st = await _native.invokeMapMethod<String, dynamic>('getVoiceAlarmStatus');
        vaExact = st?['exactAllowed'] != false;
        vaBattery = st?['ignoringBattery'] != false;
      } catch (_) {}
      var dataSaver = 'off';
      try {
        dataSaver = (await _native.invokeMethod<String>('dataSaverStatus')) ?? 'off';
      } catch (_) {}
      final perms = await widget.device.getPermissionStatuses();
      // If the profile cannot be loaded we must NOT show an empty form:
      // saving it would overwrite the real profile with blanks.
      final p = await widget.api.fetchProfile();
      var voices = <Map<String, String>>[];
      try {
        voices = await widget.api.fetchKokoroVoices();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _nameCtrl.text = p.name;
        _aliasesCtrl.text = p.aliases;
        _emailCtrl.text = p.email;
        _phoneCtrl.text = p.phone;
        _sleepStart = p.sleepStart;
        _sleepEnd = p.sleepEnd;
        _cityCtrl.text = p.city;
        _countryCtrl.text = p.country;
        _twilioNumCtrl.text = p.twilioPhoneNumber;
        _autoAnswer = p.autoAnswerCalls;
        _autoReplyEmails = p.autoReplyEmails;
        _autoReplyMessages = p.autoReplyMessages;
        _appLockEnabled = p.appLockEnabled;
        _piiMaskingEnabled = p.piiMaskingEnabled;
        _confidentialCtrl.text = p.confidentialTerms;
        _voiceEnabled = voiceOn;
        _quietHours = quiet;
        _voicePhraseCtrl.text = voicePhrase;
        _speechLang = speechLang;
        _sttEngine = sttEngineSaved == 'pc' ? 'pc' : 'phone';
        _notifAccessEnabled = notifOk;
        _screeningEnabled = screening;
        _vaExact = vaExact;
        _vaBattery = vaBattery;
        _dataSaver = dataSaver;
        _arEnabled = ar['enabled'] == true;
        _arAccessibility = ar['accessibilityEnabled'] == true;
        _arCallLog = ar['callLogGranted'] == true;
        _arSms = ar['smsGranted'] == true;
        _arWhatsapp = ar['whatsappInstalled'] != false;
        final savedMsg = (ar['message'] ?? '').toString().trim();
        _arMessageCtrl.text = savedMsg.isNotEmpty ? savedMsg : _defaultMissedCallMessage();
        _perms = perms;
        _openAiVoice = openAiVoice;
        _dialogueMode = dialogueMode;
        _voiceEngine = savedEngine.isNotEmpty
            ? savedEngine
            : (!widget.api.isStandalone ? 'pc' : (p.openaiApiKeySet ? 'openai' : 'phone'));
        _assistantStyle = p.assistantStyle;
        _geminiSet = p.geminiApiKeySet;
        _openaiSet = p.openaiApiKeySet;
        _emailSet = p.emailConfigured;
        _emailUserCtrl.text = p.emailUsername;
        _emailImapCtrl.text = p.emailImapHost;
        _emailSmtpCtrl.text = p.emailSmtpHost;
        _twilioSet = p.twilioConfigured;
        _haSet = _haUrlCtrl.text.trim().isNotEmpty && haToken.isNotEmpty;
        _kokoroVoice = p.kokoroVoice;
        _kokoroVoices = voices;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = Ui.err(e);
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    await widget.api.saveConnectionSettings(
      _backendCtrl.text,
      token: _tokenCtrl.text,
    );
    final payload = <String, dynamic>{
      'name': _nameCtrl.text.trim(),
      'aliases': _aliasesCtrl.text.trim(),
      'email': _emailCtrl.text.trim(),
      'phone': _phoneCtrl.text.trim(),
      'sleep_start': _sleepStart,
      'sleep_end': _sleepEnd,
      'city': _cityCtrl.text.trim(),
      'country': _countryCtrl.text.trim(),
      'auto_answer_calls': _autoAnswer ? 1 : 0,
      'auto_reply_emails': _autoReplyEmails ? 1 : 0,
      'auto_reply_messages': _autoReplyMessages ? 1 : 0,
      'app_lock_enabled': _appLockEnabled ? 1 : 0,
      'pii_masking_enabled': _piiMaskingEnabled ? 1 : 0,
      'confidential_terms': _confidentialCtrl.text.trim(),
      'assistant_style': _assistantStyle,
      'language': AppI18n.lang.value,
      'kokoro_voice': _kokoroVoice,
      'home_assistant_url': _haUrlCtrl.text.trim(),
      'email_username': _emailUserCtrl.text.trim(),
      'email_imap_host': _emailImapCtrl.text.trim(),
      'email_smtp_host': _emailSmtpCtrl.text.trim(),
      'email_imap_port': 993,
      'email_smtp_port': _emailSmtpCtrl.text.toLowerCase().contains('office365') ||
              _emailSmtpCtrl.text.toLowerCase().contains('outlook')
          ? 587
          : 465,
    };
    if (_emailPassCtrl.text.trim().isNotEmpty) {
      payload['email_app_password'] = _emailPassCtrl.text.trim();
    }
    if (_haTokenCtrl.text.trim().isNotEmpty) {
      payload['home_assistant_token'] = _haTokenCtrl.text.trim();
    }
    if (_geminiCtrl.text.trim().isNotEmpty) {
      payload['gemini_api_key'] = _geminiCtrl.text.trim();
    }
    if (_openAiCtrl.text.trim().isNotEmpty) {
      payload['openai_api_key'] = _openAiCtrl.text.trim();
    }
    if (_twilioSidCtrl.text.trim().isNotEmpty) {
      payload['twilio_account_sid'] = _twilioSidCtrl.text.trim();
    }
    if (_twilioTokenCtrl.text.trim().isNotEmpty) {
      payload['twilio_auth_token'] = _twilioTokenCtrl.text.trim();
    }
    if (_twilioNumCtrl.text.trim().isNotEmpty) {
      payload['twilio_phone_number'] = _twilioNumCtrl.text.trim();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('kokoro_voice', _kokoroVoice);
      await prefs.setString('speech_lang', _speechLang);
      await prefs.setString('stt_engine', _sttEngine);
      await VoiceService.setEnabled(_voiceEnabled);
      await VoiceService.setOpenAiVoice(_openAiVoice);
      await VoiceService.setEngine(_voiceEngine);
      await WakeWordBridge.pushConfig(widget.api); // "Hi Personaa" uses the same voice
      await DialogueBridge.setMode(_dialogueMode);
      await DialogueBridge.push(widget.api);
      await AutoSyncService.setQuietHoursEnabled(_quietHours);
      await widget.api.local.notifications.setVoiceConfig(
        voice: _voiceEnabled,
        quiet: _quietHours,
        sleepStart: _sleepStart,
        sleepEnd: _sleepEnd,
      );
      await widget.device.setAutoReplyConfig(enabled: _arEnabled, message: _arMessageCtrl.text);
      await VoiceAssistant.setPassphrase(_voicePhraseCtrl.text);
      await widget.api.updateProfile(payload);
      _geminiCtrl.clear();
      _openAiCtrl.clear();
      _emailPassCtrl.clear();
      _haTokenCtrl.clear();
      _twilioSidCtrl.clear();
      _twilioTokenCtrl.clear();
      await _load();
      if (mounted) Ui.toast(context, AppI18n.t('Settings saved ✓', 'تم حفظ الإعدادات ✓'));
    } catch (e) {
      if (mounted) Ui.toast(context, AppI18n.t('Save failed: ${Ui.err(e)}', 'فشل الحفظ: ${Ui.err(e)}'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _defaultMissedCallMessage() => AppI18n.t(
        'Hi, sorry I missed your call. I will get back to you as soon as I can. (Automatic reply)',
        'السلام عليكم، آسف لأنني لم أتمكن من الرد على مكالمتك. سأعاود الاتصال بك في أقرب وقت. (رد تلقائي)',
      );

  Future<void> _onAutoReplyToggled(bool v) async {
    setState(() => _arEnabled = v);
    if (v) {
      await widget.device.requestAutoReplyPermissions();
    }
    await widget.device.setAutoReplyConfig(enabled: v, message: _arMessageCtrl.text);
    if (!mounted) return;
    await _load();
    if (v && mounted && !_arAccessibility) {
      Ui.toast(
        context,
        AppI18n.t('Now turn on "Personaa missed-call reply" under Accessibility for automatic WhatsApp sending.',
            'الآن فعّل "Personaa missed-call reply" في إمكانية الوصول للإرسال التلقائي عبر واتساب.'),
      );
    }
  }

  Future<String?> _askPassphrase(String title) async {
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(
            labelText: AppI18n.t('Backup passphrase (min 6 characters)', 'كلمة مرور النسخة (6 أحرف على الأقل)'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppI18n.t('Cancel', 'إلغاء')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: Text(AppI18n.t('Continue', 'متابعة')),
          ),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 400), ctrl.dispose);
    return res;
  }

  Future<void> _exportBackup() async {
    final pass = await _askPassphrase(AppI18n.t('Encrypt backup', 'تشفير النسخة الاحتياطية'));
    if (pass == null || !mounted) return;
    if (pass.length < 6) {
      Ui.toast(context, AppI18n.t('Use at least 6 characters.', 'استخدم 6 أحرف على الأقل.'));
      return;
    }
    try {
      final raw = await widget.api.local.exportEncryptedBackup(pass);
      final bytes = Uint8List.fromList(utf8.encode(raw));
      final now = DateTime.now();
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: AppI18n.t('Save encrypted backup', 'حفظ النسخة المشفرة'),
        fileName: 'personaa_backup_${now.year}${Ui.two(now.month)}${Ui.two(now.day)}.personaa',
        bytes: bytes,
      );
      if (!mounted) return;
      Ui.toast(
        context,
        savedPath != null
            ? AppI18n.t('Encrypted backup saved ✓', 'تم حفظ النسخة المشفرة ✓')
            : AppI18n.t('Backup cancelled.', 'تم إلغاء النسخ.'),
      );
    } catch (e) {
      if (mounted) Ui.toast(context, AppI18n.t('Backup error: ${Ui.err(e)}', 'خطأ في النسخ: ${Ui.err(e)}'));
    }
  }

  Future<void> _restoreBackup() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.any,
      withData: true,
    );
    if (res == null || res.files.isEmpty || !mounted) return;
    final f = res.files.first;
    final bytes = f.bytes ??
        (f.path != null ? await File(f.path!).readAsBytes() : null);
    if (bytes == null || !mounted) return;
    final ok = await Ui.confirm(
      context,
      title: AppI18n.t('Replace data on this phone?', 'استبدال البيانات على هذا الهاتف؟'),
      message: AppI18n.t(
        'Messages, calls, appointments, goals and reminders on this phone will be replaced by the backup.',
        'سيتم استبدال الرسائل والمكالمات والمواعيد والأهداف على هذا الهاتف بمحتوى النسخة.',
      ),
      confirmLabel: AppI18n.t('Restore', 'استعادة'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    final pass = await _askPassphrase(AppI18n.t('Backup passphrase', 'كلمة مرور النسخة'));
    if (pass == null || !mounted) return;
    try {
      await widget.api.local.importEncryptedBackup(pass, utf8.decode(bytes));
      await _load();
      if (mounted) Ui.toast(context, AppI18n.t('Backup restored ✓', 'تمت الاستعادة ✓'));
    } catch (e) {
      if (mounted) {
        Ui.toast(context, AppI18n.t('Restore failed (wrong passphrase?)', 'فشلت الاستعادة (كلمة مرور خاطئة؟)'));
      }
    }
  }

  Future<void> _showLifestyleMemory() async {
    final mem = await widget.api.local.getLifestyleMemory();
    if (!mounted) return;
    final prefHours = ((mem['preferred_hours'] as List?) ?? const []).join(', ');
    final contacts = ((mem['frequent_contacts'] as Map?) ?? const {})
        .entries
        .map((e) => '${e.key} (${e.value})')
        .take(8)
        .join(', ');
    final signals = ((mem['recent_signals'] as List?) ?? const []).take(6).join(' • ');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppI18n.t('What Personaa has learned', 'ما تعلمه بيرسونا')),
        content: Text(
          '${AppI18n.t('Active hours', 'الساعات النشطة')}: ${prefHours.isEmpty ? AppI18n.t('learning…', 'جارٍ التعلم…') : prefHours}\n\n'
          '${AppI18n.t('Frequent contacts', 'جهات متكررة')}: ${contacts.isEmpty ? AppI18n.t('learning…', 'جارٍ التعلم…') : contacts}\n\n'
          '${AppI18n.t('Recent signals', 'إشارات حديثة')}: $signals',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppI18n.t('Close', 'إغلاق')),
          ),
        ],
      ),
    );
  }

  Future<void> _testServer() async {
    await widget.api.saveConnectionSettings(_backendCtrl.text, token: _tokenCtrl.text);
    _backendCtrl.text = widget.api.baseUrl;
    setState(() => _serverMsg = AppI18n.t('Checking…', 'جارٍ الفحص…'));
    final res = await widget.api.testBackendConnection();
    if (mounted) setState(() => _serverMsg = (res['detail'] ?? '').toString());
  }

  Future<void> _pairWithQr() async {
    try {
      final res = await widget.api.pairWithQr(widget.device);
      if (res == null || !mounted) return;
      setState(() {
        _backendCtrl.text = widget.api.baseUrl;
        _tokenCtrl.text = widget.api.apiToken;
        _serverMsg = res.message;
      });
      Ui.toast(
        context,
        res.ok
            ? AppI18n.t('Paired with your PC ✓', 'تم الربط مع الكمبيوتر ✓')
            : res.message,
      );
    } catch (e) {
      if (mounted) Ui.toast(context, Ui.err(e));
    }
  }

  Future<void> _testGemini() async {
    final key = _geminiCtrl.text.trim();
    if (key.isEmpty) {
      setState(() => _geminiMsg = AppI18n.t('Paste a key first.', 'الصق المفتاح أولاً.'));
      return;
    }
    setState(() => _geminiMsg = AppI18n.t('Testing…', 'جارٍ الاختبار…'));
    final res = await widget.api.testGeminiKey(key);
    if (!mounted) return;
    setState(() {
      _geminiMsg = (res['detail'] ?? '').toString();
      if (res['ok'] == true) _geminiSet = true;
    });
  }

  // ---------- UI helpers ----------

  Widget _section({
    required IconData icon,
    required String title,
    required String subtitle,
    bool ok = true,
    bool initiallyExpanded = false,
    required List<Widget> children,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          shape: const Border(),
          leading: CircleAvatar(
            backgroundColor: cs.primaryContainer,
            child: Icon(icon, color: cs.onPrimaryContainer, size: 20),
          ),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Row(
            children: [
              Icon(ok ? Icons.check_circle : Icons.error_outline,
                  size: 14, color: ok ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
              const SizedBox(width: 4),
              Expanded(child: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
          ),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          children: children,
        ),
      ),
    );
  }

  Widget _field(TextEditingController c, String label,
      {bool obscure = false, String? hint, String? helper, TextInputType? type, int lines = 1}) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: TextField(
        controller: c,
        obscureText: obscure,
        keyboardType: type,
        maxLines: obscure ? 1 : lines,
        decoration: InputDecoration(labelText: label, hintText: hint, helperText: helper, helperMaxLines: 2),
      ),
    );
  }

  Widget _switch(String title, String subtitle, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: value,
      onChanged: onChanged,
      title: Text(title),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
    );
  }

  Widget _timeButton(String label, String value, ValueChanged<String> onPicked) {
    return Expanded(
      child: OutlinedButton(
        onPressed: () async {
          final t = await Ui.pickTime(context, value);
          if (t != null && mounted) setState(() => onPicked(t));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Text(label, style: const TextStyle(fontSize: 12)),
              Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }

  String _permLabel(String key) {
    switch (key) {
      case 'Contacts':
        return AppI18n.t('Contacts', 'جهات الاتصال');
      case 'Calendar':
        return AppI18n.t('Calendar', 'التقويم');
      case 'Phone':
        return AppI18n.t('Phone', 'الهاتف');
      case 'SMS':
        return AppI18n.t('SMS (optional)', 'الرسائل النصية (اختياري)');
      case 'Location':
        return AppI18n.t('Location', 'الموقع');
      case 'Notifications':
        return AppI18n.t('Notifications', 'الإشعارات');
      case 'Nearby':
        return AppI18n.t('Nearby devices', 'الأجهزة القريبة');
      default:
        return key;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_loadError != null) {
      body = ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ErrorState(
            message: AppI18n.t(
              'Could not load your settings, so editing is paused to avoid overwriting them.\n$_loadError',
              'تعذر تحميل الإعدادات، لذا أُوقف التعديل حتى لا تُستبدل.\n$_loadError',
            ),
            onRetry: _load,
          ),
          Text(AppI18n.t('PC Server connection', 'اتصال خادم الكمبيوتر'), style: const TextStyle(fontWeight: FontWeight.w600)),
          _field(_backendCtrl, AppI18n.t('PC Server URL (blank = phone only)', 'رابط الخادم (فارغ = الهاتف فقط)')),
          _field(_tokenCtrl, AppI18n.t('API token (X-PA-Token)', 'رمز الأمان (X-PA-Token)'), obscure: true),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: () async {
              await widget.api.saveConnectionSettings(_backendCtrl.text, token: _tokenCtrl.text);
              await _load();
            },
            child: Text(AppI18n.t('Save connection & retry', 'حفظ الاتصال وإعادة المحاولة')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              await _pairWithQr();
              await _load();
            },
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(AppI18n.t('Scan QR from PC & retry', 'مسح QR من الكمبيوتر وإعادة المحاولة')),
          ),
        ],
      );
    } else {
      final missingPerms = _perms.entries.where((e) => !e.value && e.key != 'SMS').length;
      final aiOk = !widget.api.isStandalone || _geminiSet || _openaiSet;
      body = ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          _section(
            icon: Icons.person_outline,
            title: AppI18n.t('Profile & language', 'الملف الشخصي واللغة'),
            subtitle: '${_nameCtrl.text} · ${AppI18n.isAr ? 'العربية' : 'English'}',
            initiallyExpanded: true,
            children: [
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'en', label: Text('English')),
                  ButtonSegment(value: 'ar', label: Text('العربية')),
                ],
                selected: {AppI18n.lang.value},
                onSelectionChanged: (s) async {
                  await AppI18n.setLanguage(s.first);
                  if (mounted) setState(() {});
                },
              ),
              _field(_nameCtrl, AppI18n.t('Your name', 'الاسم')),
              _field(
                _aliasesCtrl,
                AppI18n.t('Other names people call you (comma separated)', 'أسماء أخرى يناديك بها الناس (افصل بفاصلة)'),
              ),
              _field(_emailCtrl, AppI18n.t('Email address', 'البريد الإلكتروني'), type: TextInputType.emailAddress),
              _field(_phoneCtrl, AppI18n.t('Phone number', 'رقم الجوال'), type: TextInputType.phone),
              Row(
                children: [
                  Expanded(child: _field(_cityCtrl, AppI18n.t('City (weather & prayer)', 'المدينة (الطقس والصلاة)'))),
                  const SizedBox(width: 8),
                  Expanded(child: _field(_countryCtrl, AppI18n.t('Country', 'الدولة'))),
                ],
              ),
              const SizedBox(height: 12),
              Text(AppI18n.t('Sleep hours (no bookings or spoken alerts)', 'ساعات النوم (بلا حجوزات أو تنبيهات صوتية)')),
              const SizedBox(height: 6),
              Row(
                children: [
                  _timeButton(AppI18n.t('From', 'من'), _sleepStart, (v) => _sleepStart = v),
                  const SizedBox(width: 8),
                  _timeButton(AppI18n.t('To', 'إلى'), _sleepEnd, (v) => _sleepEnd = v),
                ],
              ),
            ],
          ),
          _section(
            icon: Icons.record_voice_over_outlined,
            title: AppI18n.t('Assistant & voice', 'المساعد والصوت'),
            subtitle: _voiceEnabled
                ? AppI18n.t('Voice on${_quietHours ? ' · quiet hours' : ''}', 'الصوت مفعل${_quietHours ? ' · ساعات هدوء' : ''}')
                : AppI18n.t('Voice off', 'الصوت متوقف'),
            children: [
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _assistantStyle,
                decoration: InputDecoration(labelText: AppI18n.t('Personality', 'الشخصية')),
                items: [
                  DropdownMenuItem(value: 'mate', child: Text(AppI18n.t('Friendly mate', 'صديق ودود'))),
                  DropdownMenuItem(value: 'coach', child: Text(AppI18n.t('Strict coach', 'مدرب صارم'))),
                  DropdownMenuItem(value: 'executive', child: Text(AppI18n.t('Executive secretary', 'سكرتير تنفيذي'))),
                  DropdownMenuItem(value: 'calm', child: Text(AppI18n.t('Calm mentor', 'مرشد هادئ'))),
                ],
                onChanged: (v) => setState(() => _assistantStyle = v ?? 'mate'),
              ),
              _switch(
                AppI18n.t('Speak replies aloud', 'نطق الردود بالصوت'),
                AppI18n.t('Uses the one voice chosen below', 'يستخدم الصوت الواحد المختار أدناه'),
                _voiceEnabled,
                (v) => setState(() => _voiceEnabled = v),
              ),
              _switch(
                AppI18n.t('Quiet hours', 'ساعات الهدوء'),
                AppI18n.t('No spoken alerts while sleeping or in a meeting (notifications still show).',
                    'لا تنبيهات صوتية أثناء النوم أو الاجتماعات (تبقى الإشعارات).'),
                _quietHours,
                (v) => setState(() => _quietHours = v),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_vaExact && _vaBattery ? Icons.check_circle : Icons.error_outline,
                    color: _vaExact && _vaBattery ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
                title: Text(AppI18n.t('Spoken reminders with the screen locked', 'التذكيرات الصوتية والشاشة مقفلة')),
                subtitle: Text(_vaExact && _vaBattery
                    ? AppI18n.t('Ready: reminders and appointment alerts are read aloud even when locked.',
                        'جاهز: تُقرأ التذكيرات وتنبيهات المواعيد بصوت عالٍ حتى والشاشة مقفلة.')
                    : AppI18n.t('Allow exact alarms and unrestricted battery, otherwise Android may delay or skip them.',
                        'اسمح بالمنبهات الدقيقة وبدون قيود البطارية، وإلا قد يؤخر أندرويد التذكيرات أو يتجاوزها.')),
                trailing: _vaExact && _vaBattery
                    ? null
                    : Wrap(
                        spacing: 4,
                        children: [
                          if (!_vaExact)
                            TextButton(
                              onPressed: () async {
                                try {
                                  await _native.invokeMethod('openExactAlarmSettings');
                                } catch (_) {}
                              },
                              child: Text(AppI18n.t('Alarms', 'المنبهات')),
                            ),
                          if (!_vaBattery)
                            TextButton(
                              onPressed: () async {
                                try {
                                  await _native.invokeMethod('openBatterySettings');
                                } catch (_) {}
                              },
                              child: Text(AppI18n.t('Battery', 'البطارية')),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 8),
              Text(AppI18n.t('Voice (one choice)', 'الصوت (اختيار واحد)'), style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: 'pc', label: Text(AppI18n.t('PC voice', 'صوت الكمبيوتر'))),
                  ButtonSegment(value: 'openai', label: Text(AppI18n.t('ChatGPT', 'ChatGPT'))),
                  ButtonSegment(value: 'phone', label: Text(AppI18n.t('Phone', 'الهاتف'))),
                ],
                selected: {_voiceEngine},
                onSelectionChanged: (v) => setState(() => _voiceEngine = v.first),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 6),
                child: Text(
                  switch (_voiceEngine) {
                    'pc' => AppI18n.t(
                        'Free and private: Kokoro (English) and Piper (Arabic) on your PC. Needs the PC server to be on and reachable.',
                        'مجاني وخاص: Kokoro (إنجليزي) و Piper (عربي) على الكمبيوتر. يحتاج أن يكون الخادم يعمل ومتاحاً.'),
                    'openai' => AppI18n.t(
                        'Natural voice from OpenAI. Needs your OpenAI key and internet (uses data).',
                        'صوت طبيعي من OpenAI. يحتاج مفتاح OpenAI والإنترنت (يستهلك بيانات).'),
                    _ => AppI18n.t(
                        "The phone's built-in voice. Works offline, sounds more robotic.",
                        'صوت الهاتف المدمج. يعمل دون إنترنت وصوته أقرب للآلي.'),
                  },
                  style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
              if (_voiceEngine == 'pc')
                _kokoroVoices.isEmpty
                    ? Text(
                        widget.api.isStandalone
                            ? AppI18n.t('Connect the PC server to pick a PC voice.', 'اربط خادم الكمبيوتر لاختيار صوت.')
                            : AppI18n.t('PC voices could not be loaded: is the PC server running?', 'تعذر تحميل أصوات الكمبيوتر: هل الخادم يعمل؟'),
                        style: const TextStyle(fontSize: 12.5, color: Color(0xFFEF6C00)),
                      )
                    : DropdownButtonFormField<String>(
                        initialValue: _kokoroVoices.any((v) => v['id'] == _kokoroVoice) ? _kokoroVoice : _kokoroVoices.first['id'],
                        decoration: InputDecoration(labelText: AppI18n.t('PC voice (English; Arabic uses Piper)', 'صوت الكمبيوتر (الإنجليزي؛ العربي Piper)')),
                        items: _kokoroVoices.map((v) => DropdownMenuItem(value: v['id'], child: Text('${v['label']}'))).toList(),
                        onChanged: (v) => setState(() => _kokoroVoice = v ?? 'af_heart'),
                      ),
              if (_voiceEngine == 'openai')
                DropdownButtonFormField<String>(
                  initialValue: VoiceService.openAiVoices.contains(_openAiVoice) ? _openAiVoice : 'nova',
                  decoration: InputDecoration(labelText: AppI18n.t('ChatGPT voice', 'صوت ChatGPT')),
                  items: VoiceService.openAiVoices.map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                  onChanged: (v) => setState(() => _openAiVoice = v ?? 'nova'),
                ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: () async {
                    await VoiceService.setEngine(_voiceEngine);
                    await VoiceService.setOpenAiVoice(_openAiVoice);
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setString('kokoro_voice', _kokoroVoice);
                    await VoiceService.speak(
                      AppI18n.t('Hello! Personaa voice is ready.', 'مرحباً! صوت بيرسونا جاهز.'),
                      vault: widget.api.local.vault,
                      force: true,
                    );
                  },
                  icon: const Icon(Icons.volume_up),
                  label: Text(AppI18n.t('Test this voice', 'جرّب هذا الصوت')),
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _sttEngine,
                decoration: InputDecoration(
                  labelText: AppI18n.t('Voice recognition engine', 'محرك التعرف على الصوت'),
                  helperText: AppI18n.t(
                    'PC Whisper is more accurate for Arabic + English; it needs the PC server. Falls back to the phone if the PC is off.',
                    'Whisper على الكمبيوتر أدق للعربية والإنجليزية ويحتاج خادم الكمبيوتر. يعود لمحرك الهاتف إن كان الكمبيوتر مغلقاً.',
                  ),
                  helperMaxLines: 3,
                ),
                items: [
                  DropdownMenuItem(value: 'phone', child: Text(AppI18n.t('Phone (Google speech)', 'الهاتف (Google)'))),
                  DropdownMenuItem(value: 'pc', child: Text(AppI18n.t('PC Whisper (better)', 'Whisper على الكمبيوتر (أفضل)'))),
                ],
                onChanged: (v) => setState(() => _sttEngine = v ?? 'phone'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: const ['', 'ar-SA', 'en-US'].contains(_speechLang) ? _speechLang : '',
                decoration: InputDecoration(labelText: AppI18n.t('Microphone language', 'لغة الميكروفون')),
                items: [
                  DropdownMenuItem(value: '', child: Text(AppI18n.t('Auto (phone default)', 'تلقائي (لغة الهاتف)'))),
                  const DropdownMenuItem(value: 'ar-SA', child: Text('العربية (السعودية)')),
                  const DropdownMenuItem(value: 'en-US', child: Text('English (US)')),
                ],
                onChanged: (v) => setState(() => _speechLang = v ?? ''),
              ),
              _field(
                _voicePhraseCtrl,
                AppI18n.t('Voice passphrase (optional)', 'كلمة أمان صوتية (اختياري)'),
                obscure: true,
                helper: AppI18n.t(
                  'Say it with sensitive voice commands. Android speech input does not check voice tone.',
                  'قلها مع الأوامر الحساسة. إدخال الصوت في أندرويد لا يتحقق من نبرة الصوت.',
                ),
              ),
            ],
          ),
          _section(
            icon: Icons.shield_outlined,
            title: AppI18n.t('Privacy & security', 'الخصوصية والأمان'),
            subtitle: [
              if (_appLockEnabled) AppI18n.t('App lock', 'قفل التطبيق'),
              if (_piiMaskingEnabled) AppI18n.t('AI masking', 'إخفاء البيانات'),
            ].join(' · '),
            ok: _appLockEnabled && _piiMaskingEnabled,
            children: [
              _switch(
                AppI18n.t('Fingerprint / PIN lock', 'قفل بالبصمة / الرمز'),
                AppI18n.t('Locks after 1 minute away; background sync keeps running.', 'يقفل بعد دقيقة من الخروج؛ تستمر المزامنة.'),
                _appLockEnabled,
                (v) => setState(() => _appLockEnabled = v),
              ),
              _switch(
                AppI18n.t('Mask personal & business info before AI', 'إخفاء البيانات قبل الذكاء الاصطناعي'),
                AppI18n.t('Emails, phones, IBAN, CR, VAT, IDs, company and personal names', 'البريد، الجوال، الآيبان، السجل، الضريبة، الهوية والأسماء'),
                _piiMaskingEnabled,
                (v) => setState(() => _piiMaskingEnabled = v),
              ),
              _field(
                _confidentialCtrl,
                AppI18n.t('Extra words to mask (comma-separated)', 'كلمات إضافية للإخفاء (بفواصل)'),
                hint: 'Acme Trading, Project Falcon',
              ),
              _switch(
                AppI18n.t('Auto-respond to emails', 'الرد التلقائي على البريد'),
                AppI18n.t('Off = ask before sending', 'إيقاف = السؤال قبل الإرسال'),
                _autoReplyEmails,
                (v) => setState(() => _autoReplyEmails = v),
              ),
              _switch(
                AppI18n.t('Auto-respond to messages', 'الرد التلقائي على الرسائل'),
                AppI18n.t('Off = ask before sending', 'إيقاف = السؤال قبل الإرسال'),
                _autoReplyMessages,
                (v) => setState(() => _autoReplyMessages = v),
              ),
            ],
          ),
          _section(
            icon: Icons.hub_outlined,
            title: AppI18n.t('Connections', 'الاتصالات'),
            subtitle: [
              widget.api.isStandalone ? AppI18n.t('Phone only', 'الهاتف فقط') : AppI18n.t('PC server', 'خادم الكمبيوتر'),
              if (_geminiSet) 'Gemini',
              if (_openaiSet) 'OpenAI',
              if (_emailSet) AppI18n.t('Email', 'البريد'),
              if (_haSet) AppI18n.t('Smart home', 'المنزل الذكي'),
            ].join(' · '),
            ok: aiOk,
            children: [
              SectionTitle(AppI18n.t('Private PC server', 'خادم الكمبيوتر الخاص')),
              Text(
                AppI18n.t(
                  'Run start_pc_server.bat, then tap "Scan QR from PC" (or paste the https URL and API token it shows). Leave blank to run on the phone only.',
                  'شغّل start_pc_server.bat ثم اضغط "مسح رمز QR من الكمبيوتر" (أو الصق الرابط ورمز الأمان). اتركه فارغاً للعمل على الهاتف فقط.',
                ),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
              _field(_backendCtrl, AppI18n.t('PC Server URL', 'رابط خادم الكمبيوتر'), hint: 'https://xxxx.trycloudflare.com'),
              _field(_tokenCtrl, AppI18n.t('API token (X-PA-Token)', 'رمز الأمان (X-PA-Token)'), obscure: true),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _pairWithQr,
                    icon: const Icon(Icons.qr_code_scanner, size: 18),
                    label: Text(AppI18n.t('Scan QR from PC', 'مسح رمز QR من الكمبيوتر')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _testServer,
                    icon: const Icon(Icons.cloud_done_outlined, size: 18),
                    label: Text(AppI18n.t('Test', 'اختبار')),
                  ),
                ],
              ),
              if (_serverMsg != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_serverMsg!, style: const TextStyle(fontSize: 12)),
                ),
              SectionTitle(AppI18n.t('AI keys (phone mode)', 'مفاتيح الذكاء الاصطناعي (وضع الهاتف)')),
              _field(
                _geminiCtrl,
                _geminiSet
                    ? AppI18n.t('Gemini API key — saved (leave blank to keep)', 'مفتاح Gemini — محفوظ (اتركه فارغاً)')
                    : AppI18n.t('Gemini API key (free)', 'مفتاح Gemini (مجاني)'),
                obscure: true,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton(onPressed: _testGemini, child: Text(AppI18n.t('Test key', 'اختبار المفتاح'))),
                  TextButton.icon(
                    onPressed: () => launchUrl(Uri.parse('https://aistudio.google.com/app/apikey'),
                        mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: Text(AppI18n.t('Get a free key', 'احصل على مفتاح مجاني')),
                  ),
                  if (_geminiMsg != null) Text(_geminiMsg!, style: const TextStyle(fontSize: 12)),
                ],
              ),
              _field(
                _openAiCtrl,
                _openaiSet
                    ? AppI18n.t('OpenAI API key — saved (leave blank to keep)', 'مفتاح OpenAI — محفوظ (اتركه فارغاً)')
                    : AppI18n.t('OpenAI API key (optional: ChatGPT + natural voice)', 'مفتاح OpenAI (اختياري)'),
                obscure: true,
              ),
              SectionTitle(AppI18n.t('Email sync & direct send', 'مزامنة البريد والإرسال المباشر')),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ActionChip(
                    label: const Text('Gmail'),
                    onPressed: () => setState(() {
                      _emailImapCtrl.text = 'imap.gmail.com';
                      _emailSmtpCtrl.text = 'smtp.gmail.com';
                    }),
                  ),
                  ActionChip(
                    label: const Text('Outlook / O365'),
                    onPressed: () => setState(() {
                      _emailImapCtrl.text = 'outlook.office365.com';
                      _emailSmtpCtrl.text = 'smtp.office365.com';
                    }),
                  ),
                  if (widget.sync != null)
                    ActionChip(
                      avatar: const Icon(Icons.login, size: 16),
                      label: Text(AppI18n.t('Sign in with Google', 'تسجيل الدخول بـ Google')),
                      onPressed: () async {
                        final err = await widget.sync!.connectGmail();
                        if (mounted) Ui.toast(context, err ?? AppI18n.t('Gmail connected ✓', 'تم ربط Gmail ✓'));
                      },
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.vpn_key, size: 16),
                    label: Text(AppI18n.t('Get Gmail app password', 'كلمة مرور تطبيقات Gmail')),
                    onPressed: () => launchUrl(Uri.parse('https://myaccount.google.com/apppasswords'),
                        mode: LaunchMode.externalApplication),
                  ),
                ],
              ),
              _field(_emailUserCtrl, AppI18n.t('Email account', 'حساب البريد'), type: TextInputType.emailAddress),
              _field(
                _emailPassCtrl,
                _emailSet
                    ? AppI18n.t('App password — saved (leave blank to keep)', 'كلمة مرور التطبيقات — محفوظة')
                    : AppI18n.t('App password (16 characters)', 'كلمة مرور التطبيقات (16 حرفاً)'),
                obscure: true,
              ),
              Row(
                children: [
                  Expanded(child: _field(_emailImapCtrl, AppI18n.t('IMAP host', 'خادم IMAP'))),
                  const SizedBox(width: 8),
                  Expanded(child: _field(_emailSmtpCtrl, AppI18n.t('SMTP host', 'خادم SMTP'))),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: widget.api.isStandalone && _backendCtrl.text.trim().isEmpty
                    ? null
                    : () async {
                        await _save();
                        final res = await widget.api.syncEmailImap();
                        if (mounted) Ui.toast(context, (res['detail'] ?? '').toString());
                      },
                icon: const Icon(Icons.mark_email_read_outlined, size: 18),
                label: Text(AppI18n.t('Save & sync unread now (PC server)', 'حفظ ومزامنة غير المقروء (الخادم)')),
              ),
              SectionTitle(AppI18n.t('Smart home (Home Assistant)', 'المنزل الذكي (Home Assistant)')),
              _field(_haUrlCtrl, AppI18n.t('Home Assistant URL', 'رابط Home Assistant'), hint: 'http://homeassistant.local:8123'),
              _field(
                _haTokenCtrl,
                _haSet
                    ? AppI18n.t('Access token — saved (leave blank to keep)', 'رمز الوصول — محفوظ')
                    : AppI18n.t('Long-lived access token', 'رمز وصول طويل الأمد'),
                obscure: true,
              ),
              SectionTitle(AppI18n.t('Phone calls (Twilio, optional)', 'المكالمات (Twilio، اختياري)')),
              _switch(
                AppI18n.t('Auto-answer calls', 'الرد التلقائي على المكالمات'),
                AppI18n.t('Android call screening (free) · Twilio for forwarded calls', 'فحص المكالمات (مجاني) · Twilio للمكالمات المحولة'),
                _autoAnswer,
                (v) => setState(() => _autoAnswer = v),
              ),
              _field(_twilioSidCtrl, _twilioSet ? 'Twilio SID — ${AppI18n.t('saved', 'محفوظ')}' : 'Twilio Account SID'),
              _field(_twilioTokenCtrl, 'Twilio Auth Token', obscure: true),
              _field(_twilioNumCtrl, AppI18n.t('Twilio phone number', 'رقم Twilio'), type: TextInputType.phone),
            ],
          ),
          _section(
            icon: Icons.record_voice_over_outlined,
            title: AppI18n.t('Hands-free "Hi Personaa"', 'التحدث دون لمس "هلا بيرسونا"'),
            subtitle: AppI18n.t('Wake word, summary by voice, locked-phone rules', 'كلمة التنبيه والملخص بالصوت وقواعد الهاتف المقفل'),
            children: [WakeWordPanel(api: widget.api)],
          ),
          _section(
            icon: Icons.phone_in_talk_outlined,
            title: AppI18n.t('Call transcripts', 'نسخ المكالمات'),
            subtitle: AppI18n.t('Arabic and English text, summary and suggested actions', 'نص عربي وإنجليزي وملخص وإجراءات مقترحة'),
            children: [CallTranscriptsPanel(api: widget.api)],
          ),
          _section(
            icon: Icons.notifications_active_outlined,
            title: AppI18n.t('Background mode', 'وضع الخلفية'),
            subtitle: AppI18n.t('Keep checking and notifying after you close the app', 'متابعة المراقبة والتنبيه بعد إغلاق التطبيق'),
            children: const [BackgroundPanel()],
          ),
          _section(
            icon: Icons.folder_copy_outlined,
            title: AppI18n.t('Documents & Drive', 'المستندات وDrive'),
            subtitle: AppI18n.t('Where Word / PowerPoint / Excel files are saved, and Google Drive', 'مكان حفظ ملفات Word وPowerPoint وExcel وGoogle Drive'),
            children: [DocumentsPanel(api: widget.api)],
          ),
          _section(
            icon: Icons.phone_missed_outlined,
            title: AppI18n.t('Missed calls', 'المكالمات الفائتة'),
            subtitle: _arEnabled
                ? (_arAccessibility
                    ? AppI18n.t('Auto-reply on', 'الرد التلقائي مفعل')
                    : AppI18n.t('On — needs accessibility access', 'مفعل — يحتاج صلاحية إمكانية الوصول'))
                : AppI18n.t('Off', 'متوقف'),
            ok: _arEnabled && _arAccessibility && _arCallLog,
            children: [
              _switch(
                AppI18n.t('Reply to missed calls automatically', 'الرد تلقائياً على المكالمات الفائتة'),
                AppI18n.t(
                  'Sends your message on WhatsApp, or SMS if the caller has no WhatsApp. One reply per missed call. '
                      'Business and toll-free numbers (800, 900, 920…) never get a reply.',
                  'يرسل رسالتك على واتساب، أو SMS إذا لم يكن لدى المتصل واتساب. رد واحد لكل مكالمة فائتة. '
                      'الأرقام التجارية والمجانية (800، 900، 920…) لا يُرد عليها أبداً.',
                ),
                _arEnabled,
                _onAutoReplyToggled,
              ),
              _field(_arMessageCtrl, AppI18n.t('Reply message', 'نص الرد'), lines: 3),
              const SizedBox(height: 4),
              DropdownButtonFormField<String>(
                initialValue: _dialogueMode,
                isExpanded: true,
                decoration: InputDecoration(labelText: AppI18n.t('When the caller answers', 'عندما يرد المتصل')),
                items: [
                  DropdownMenuItem(value: 'auto', child: Text(AppI18n.t('Talk to them and book times by itself', 'يحاورهم ويحجز المواعيد تلقائياً'))),
                  DropdownMenuItem(value: 'ask', child: Text(AppI18n.t('Prepare the reply, I send it', 'يجهّز الرد وأرسله أنا'))),
                  DropdownMenuItem(value: 'off', child: Text(AppI18n.t('Do nothing (inbox only)', 'لا شيء (الوارد فقط)'))),
                ],
                onChanged: (v) => setState(() => _dialogueMode = v ?? 'auto'),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 6),
                child: Text(
                  widget.api.isStandalone
                      ? AppI18n.t('This needs the PC server (it understands the replies). Connect it first.', 'يحتاج خادم الكمبيوتر (هو من يفهم الردود). اربطه أولاً.')
                      : AppI18n.t(
                          'If they ask for an appointment: offers 3 free times, books the one they pick and confirms. If they ask for a call back: adds it to your actions. Other messages are never answered.',
                          'إذا طلبوا موعداً: يعرض 3 أوقات متاحة ويحجز ما يختارونه ويؤكد. إذا طلبوا اتصالاً: يضيفه لمهامك. الرسائل الأخرى لا يُرد عليها.'),
                  style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_arAccessibility ? Icons.check_circle : Icons.error_outline,
                    color: _arAccessibility ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
                title: Text(AppI18n.t('Automatic WhatsApp sending (accessibility)', 'إرسال واتساب تلقائي (إمكانية الوصول)')),
                subtitle: Text(AppI18n.t(
                  'Turn on "Personaa missed-call reply". If blocked: App info → ⋮ → Allow restricted settings. '
                      'Without it you get a "tap to send" notification instead.',
                  'فعّل "Personaa missed-call reply". إذا كان محظوراً: معلومات التطبيق ← ⋮ ← السماح بالإعدادات المقيدة. '
                      'بدونه يصلك إشعار "اضغط للإرسال" بدلاً من ذلك.',
                )),
                trailing: TextButton(
                  onPressed: () async {
                    await widget.device.openAccessibilitySettings();
                  },
                  child: Text(AppI18n.t('Open', 'فتح')),
                ),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: () async {
                    try {
                      await _native.invokeMethod('openAppDetailsSettings');
                    } catch (_) {}
                  },
                  icon: const Icon(Icons.lock_open_outlined, size: 18),
                  label: Text(AppI18n.t('Allow restricted settings (opens App info)', 'السماح بالإعدادات المقيدة (يفتح معلومات التطبيق)')),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_arCallLog ? Icons.check_circle : Icons.error_outline,
                    color: _arCallLog ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
                title: Text(AppI18n.t('Call log access (to detect missed calls)', 'الوصول لسجل المكالمات (لاكتشاف الفائتة)')),
                trailing: TextButton(
                  onPressed: _arCallLog
                      ? null
                      : () async {
                          await widget.device.requestAutoReplyPermissions();
                          await widget.device.setAutoReplyConfig(enabled: _arEnabled, message: _arMessageCtrl.text);
                          await _load();
                        },
                  child: Text(_arCallLog ? AppI18n.t('On', 'مفعل') : AppI18n.t('Allow', 'سماح')),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_arSms ? Icons.check_circle : Icons.info_outline,
                    color: _arSms ? const Color(0xFF2E7D32) : cs.outline),
                title: Text(AppI18n.t('SMS (for callers without WhatsApp)', 'الرسائل النصية (لمن ليس لديه واتساب)')),
                subtitle: _arWhatsapp
                    ? null
                    : Text(AppI18n.t('WhatsApp is not installed: SMS is used.', 'واتساب غير مثبت: سيتم استخدام SMS.')),
                trailing: TextButton(
                  onPressed: _arSms
                      ? null
                      : () async {
                          await widget.device.requestAutoReplyPermissions();
                          await _load();
                        },
                  child: Text(_arSms ? AppI18n.t('On', 'مفعل') : AppI18n.t('Allow', 'سماح')),
                ),
              ),
              Text(
                AppI18n.t(
                  'WhatsApp can only be driven while the phone is unlocked: replies to calls missed while locked go out right after you unlock.',
                  'لا يمكن التحكم بواتساب والهاتف مقفل: الردود على المكالمات الفائتة أثناء القفل تُرسل فور فتح الهاتف.',
                ),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ],
          ),
          _section(
            icon: Icons.phonelink_setup_outlined,
            title: AppI18n.t('Phone access', 'صلاحيات الهاتف'),
            subtitle: missingPerms == 0 && _notifAccessEnabled && _screeningEnabled
                ? AppI18n.t('All set', 'كل شيء جاهز')
                : AppI18n.t('Some access is missing', 'بعض الصلاحيات ناقصة'),
            ok: missingPerms == 0 && _notifAccessEnabled && _screeningEnabled,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.lock_open_outlined, color: Color(0xFFEF6C00)),
                title: Text(AppI18n.t('Allow restricted settings', 'السماح بالإعدادات المقيدة')),
                subtitle: Text(AppI18n.t(
                  'Android blocks message reading and automatic sending for apps installed outside the Play Store until you allow it: '
                      'App info → ⋮ (top right) → Allow restricted settings. The ⋮ appears after you first try to turn the access on.',
                  'يمنع أندرويد قراءة الرسائل والإرسال التلقائي للتطبيقات المثبتة من خارج متجر بلاي حتى تسمح بذلك: '
                      'معلومات التطبيق ← ⋮ (أعلى اليمين) ← السماح بالإعدادات المقيدة. تظهر ⋮ بعد أن تحاول تشغيل الوصول أول مرة.',
                )),
                trailing: TextButton(
                  onPressed: () async {
                    try {
                      await _native.invokeMethod('openAppDetailsSettings');
                    } catch (_) {}
                  },
                  child: Text(AppI18n.t('Open', 'فتح')),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_vaBattery ? Icons.check_circle : Icons.error_outline,
                    color: _vaBattery ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
                title: Text(AppI18n.t('Unrestricted battery', 'البطارية بلا قيود')),
                subtitle: Text(_vaBattery
                    ? AppI18n.t('Allowed: Personaa can keep listening, syncing and speaking in the background.',
                        'مسموح: يستطيع بيرسونا الاستماع والمزامنة والنطق في الخلفية.')
                    : AppI18n.t('Needed so Android does not stop the wake word, call replies and syncing. Samsung: also Settings → Battery → Background usage limits → Never sleeping apps.',
                        'مطلوب كي لا يوقف أندرويد كلمة التنبيه وردود المكالمات والمزامنة. سامسونج: وأيضاً الإعدادات ← البطارية ← حدود الاستخدام في الخلفية ← التطبيقات التي لا تنام.')),
                trailing: _vaBattery
                    ? null
                    : TextButton(
                        onPressed: () async {
                          try {
                            await _native.invokeMethod('requestIgnoreBattery');
                          } catch (_) {}
                        },
                        child: Text(AppI18n.t('Allow', 'سماح')),
                      ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_dataSaver == 'restricted' ? Icons.error_outline : Icons.check_circle,
                    color: _dataSaver == 'restricted' ? const Color(0xFFEF6C00) : const Color(0xFF2E7D32)),
                title: Text(AppI18n.t('Use data while Data Saver is on', 'استخدام البيانات أثناء توفير البيانات')),
                subtitle: Text(_dataSaver == 'restricted'
                    ? AppI18n.t('Data Saver is blocking Personaa in the background. Allow it, or messages, calls and reminders will not sync on mobile data.',
                        'توفير البيانات يمنع بيرسونا في الخلفية. اسمح له وإلا لن تتم مزامنة الرسائل والمكالمات والتذكيرات على بيانات الجوال.')
                    : _dataSaver == 'allowed'
                        ? AppI18n.t('Allowed: Personaa still works in the background when Data Saver is on.',
                            'مسموح: يعمل بيرسونا في الخلفية حتى مع تشغيل توفير البيانات.')
                        : AppI18n.t('Data Saver is off, so nothing is blocked. If you turn it on later, allow Personaa here.',
                            'توفير البيانات متوقف فلا شيء محظور. إذا شغّلته لاحقاً فاسمح لبيرسونا هنا.')),
                trailing: _dataSaver == 'restricted'
                    ? TextButton(
                        onPressed: () async {
                          try {
                            await _native.invokeMethod('openDataSaverException');
                          } catch (_) {}
                        },
                        child: Text(AppI18n.t('Allow', 'سماح')),
                      )
                    : TextButton(
                        onPressed: () async {
                          try {
                            await _native.invokeMethod('openDataSaverException');
                          } catch (_) {}
                        },
                        child: Text(AppI18n.t('Open', 'فتح')),
                      ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_notifAccessEnabled ? Icons.check_circle : Icons.error_outline,
                    color: _notifAccessEnabled ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
                title: Text(AppI18n.t('Message reader (notification access)', 'قارئ الرسائل (الوصول للإشعارات)')),
                subtitle: Text(AppI18n.t('If blocked: App info → ⋮ → Allow restricted settings', 'إذا كان محظوراً: معلومات التطبيق ← ⋮ ← السماح بالإعدادات المقيدة')),
                trailing: TextButton(
                  onPressed: () async {
                    try {
                      await _native.invokeMethod('openNotificationAccessSettings');
                    } catch (_) {}
                  },
                  child: Text(AppI18n.t('Open', 'فتح')),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_screeningEnabled ? Icons.check_circle : Icons.error_outline,
                    color: _screeningEnabled ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00)),
                title: Text(AppI18n.t('Caller capture (call screening)', 'التقاط المتصلين (فحص المكالمات)')),
                subtitle: Text(AppI18n.t('Logs incoming callers so you can call or WhatsApp them back.',
                    'يسجل المتصلين لتعاود الاتصال أو المراسلة.')),
                trailing: TextButton(
                  onPressed: _screeningEnabled
                      ? null
                      : () async {
                          await widget.device.requestCallScreeningRole();
                          await _load();
                        },
                  child: Text(_screeningEnabled ? AppI18n.t('On', 'مفعل') : AppI18n.t('Enable', 'تفعيل')),
                ),
              ),
              const Divider(),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in _perms.entries)
                    Pill(
                      _permLabel(e.key),
                      color: e.value ? const Color(0xFF2E7D32) : cs.outline,
                      icon: e.value ? Icons.check : Icons.close,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: () async {
                      await widget.device.requestCorePermissions();
                      await _load();
                    },
                    child: Text(AppI18n.t('Grant missing', 'منح الناقص')),
                  ),
                  TextButton(
                    onPressed: () async {
                      try {
                        await _native.invokeMethod('openAppDetailsSettings');
                      } catch (_) {}
                    },
                    child: Text(AppI18n.t('App info', 'معلومات التطبيق')),
                  ),
                ],
              ),
            ],
          ),
          _section(
            icon: Icons.backup_outlined,
            title: AppI18n.t('Data & backup', 'البيانات والنسخ الاحتياطي'),
            subtitle: AppI18n.t('AES-256 encrypted on this phone', 'مشفرة AES-256 على هذا الهاتف'),
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.cloud_upload_outlined),
                title: Text(AppI18n.t('Export encrypted backup', 'تصدير نسخة مشفرة')),
                subtitle: Text(AppI18n.t('Save to Drive or Files with a passphrase', 'احفظها في Drive أو الملفات بكلمة مرور')),
                onTap: _exportBackup,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.cloud_download_outlined),
                title: Text(AppI18n.t('Restore backup', 'استعادة نسخة')),
                onTap: _restoreBackup,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.psychology_outlined),
                title: Text(AppI18n.t('What Personaa has learned', 'ما تعلمه بيرسونا')),
                onTap: _showLifestyleMemory,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.auto_fix_high),
                title: Text(AppI18n.t('Run setup wizard again', 'تشغيل معالج الإعداد مجدداً')),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => SetupWizardScreen(
                        api: widget.api,
                        device: widget.device,
                        onFinished: () {
                          Navigator.of(context).pop();
                          _load();
                        },
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(AppI18n.t('Settings', 'الإعدادات'))),
      body: body,
      bottomNavigationBar: (_loading || _loadError != null)
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save_outlined),
                  label: Text(AppI18n.t('Save settings', 'حفظ الإعدادات')),
                ),
              ),
            ),
    );
  }
}
