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
import '../services/voice_assistant.dart';
import '../services/voice_service.dart';
import 'setup_wizard_screen.dart';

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

class _SettingsScreenState extends State<SettingsScreen> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _sleepStartCtrl = TextEditingController(text: '23:00');
  final _sleepEndCtrl = TextEditingController(text: '07:00');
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
  bool _autoAnswer = true;
  bool _autoReplyEmails = false;
  bool _autoReplyMessages = false;
  bool _appLockEnabled = true;
  bool _piiMaskingEnabled = true;
  bool _voiceEnabled = true;
  bool _notifAccessEnabled = false;
  bool _geminiSet = false;
  bool _openaiSet = false;
  bool _emailSet = false;
  bool _twilioSet = false;
  bool _loading = true;
  String _openAiVoice = 'nova';
  String _kokoroVoice = 'af_heart';
  String _speechLang = '';
  String _assistantStyle = 'mate';
  List<Map<String, String>> _kokoroVoices = [];

  @override
  void initState() {
    super.initState();
    _backendCtrl.text = widget.api.baseUrl;
    _tokenCtrl.text = widget.api.apiToken;
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _haUrlCtrl.text = prefs.getString('home_assistant_url') ?? '';
      final voiceOn = await VoiceService.isEnabled();
      final openAiVoice = await VoiceService.getOpenAiVoice();
      final voicePhrase = await VoiceAssistant.getPassphrase();
      final speechLang = (prefs.getString('speech_lang') ?? '').trim();
      bool notifOk = false;
      try {
        const ch = MethodChannel('personal_assistant/notifications');
        notifOk = await ch.invokeMethod<bool>('isNotificationAccessEnabled') ?? false;
      } catch (_) {}
      final p = await widget.api.fetchProfile();
      final voices = await widget.api.fetchKokoroVoices();
      if (!mounted) return;
      setState(() {
        _nameCtrl.text = p.name;
        _emailCtrl.text = p.email;
        _phoneCtrl.text = p.phone;
        _sleepStartCtrl.text = p.sleepStart;
        _sleepEndCtrl.text = p.sleepEnd;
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
        _voicePhraseCtrl.text = voicePhrase;
        _speechLang = speechLang;
        _notifAccessEnabled = notifOk;
        _openAiVoice = openAiVoice;
        _assistantStyle = p.assistantStyle;
        _geminiSet = p.geminiApiKeySet;
        _openaiSet = p.openaiApiKeySet;
        _emailSet = p.emailConfigured;
        _emailUserCtrl.text = p.emailUsername;
        _emailImapCtrl.text = p.emailImapHost;
        _emailSmtpCtrl.text = p.emailSmtpHost;
        _twilioSet = p.twilioConfigured;
        _kokoroVoice = p.kokoroVoice;
        _kokoroVoices = voices;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    await widget.api.saveConnectionSettings(
      _backendCtrl.text,
      token: _tokenCtrl.text,
    );
    final payload = <String, dynamic>{
      'name': _nameCtrl.text.trim(),
      'email': _emailCtrl.text.trim(),
      'phone': _phoneCtrl.text.trim(),
      'sleep_start': _sleepStartCtrl.text.trim(),
      'sleep_end': _sleepEndCtrl.text.trim(),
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
      await VoiceService.setEnabled(_voiceEnabled);
      await VoiceService.setOpenAiVoice(_openAiVoice);
      await VoiceAssistant.setPassphrase(_voicePhraseCtrl.text);
      await widget.api.updateProfile(payload);
      _geminiCtrl.clear();
      _openAiCtrl.clear();
      _emailPassCtrl.clear();
      _twilioSidCtrl.clear();
      _twilioTokenCtrl.clear();
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Settings saved')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save failed: $e')),
      );
    }
  }

  Future<String?> _askPassphrase(String title) async {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Backup Passphrase (min 6 chars)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportBackup() async {
    final pass = await _askPassphrase('Encrypt Backup for Drive / iCloud');
    if (pass == null || pass.length < 6 || !mounted) return;
    try {
      final raw = await widget.api.local.exportEncryptedBackup(pass);
      final bytes = Uint8List.fromList(utf8.encode(raw));
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save Encrypted Personaa Backup',
        fileName: 'personaa_backup.personaa',
        bytes: bytes,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(savedPath != null
              ? 'Encrypted backup saved!'
              : 'Backup cancelled.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Backup error: $e')),
      );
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
    final pass = await _askPassphrase('Enter Backup Passphrase');
    if (pass == null || !mounted) return;
    try {
      await widget.api.local.importEncryptedBackup(pass, utf8.decode(bytes));
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Backup restored on this device!')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Restore failed (wrong passphrase?): $e')),
      );
    }
  }

  Future<void> _showLifestyleMemory() async {
    final mem = await widget.api.local.getLifestyleMemory();
    if (!mounted) return;
    final prefHours = (mem['preferred_hours'] as List).join(', ');
    final contacts = (mem['frequent_contacts'] as Map)
        .entries
        .map((e) => '${e.key} (${e.value})')
        .take(8)
        .join(', ');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Learned Lifestyle Memory'),
        content: Text(
          'Preferred hours: ${prefHours.isEmpty ? 'Learning...' : prefHours}\n\n'
          'Frequent contacts: ${contacts.isEmpty ? 'Learning...' : contacts}\n\n'
          'Recent signals: ${(mem['recent_signals'] as List).take(6).join(' • ')}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          children: [
            Chip(
              avatar: Icon(_geminiSet ? Icons.check_circle : Icons.warning_amber, size: 18),
              label: Text(_geminiSet ? 'Gemini AI: Connected' : 'Gemini AI: Not set'),
            ),
            Chip(
              avatar: Icon(_twilioSet ? Icons.check_circle : Icons.phone_disabled, size: 18),
              label: Text(_twilioSet ? 'Twilio: Configured' : 'Twilio: Optional'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () {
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
          icon: const Icon(Icons.auto_fix_high),
          label: Text(AppI18n.t('Run Guided Setup Wizard', 'تشغيل معالج الإعداد')),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: AppI18n.lang.value,
          decoration: InputDecoration(
            labelText: AppI18n.t('App Language / لغة التطبيق', 'لغة التطبيق / App Language'),
            border: const OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'en', child: Text('English')),
            DropdownMenuItem(value: 'ar', child: Text('العربية (Arabic)')),
          ],
          onChanged: (v) async {
            await AppI18n.setLanguage(v ?? 'en');
            if (mounted) setState(() {});
          },
        ),
        const Divider(height: 24),
        TextField(controller: _nameCtrl, decoration: InputDecoration(labelText: AppI18n.t('Your Name', 'الاسم'))),
        TextField(controller: _emailCtrl, decoration: InputDecoration(labelText: AppI18n.t('Email Address', 'البريد الإلكتروني'))),
        TextField(controller: _phoneCtrl, decoration: InputDecoration(labelText: AppI18n.t('Phone Number', 'رقم الجوال'))),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _sleepStartCtrl,
                decoration: InputDecoration(labelText: AppI18n.t('Sleep Start (HH:MM)', 'بداية النوم (HH:MM)')),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _sleepEndCtrl,
                decoration: InputDecoration(labelText: AppI18n.t('Sleep End (HH:MM)', 'نهاية النوم (HH:MM)')),
              ),
            ),
          ],
        ),
        SwitchListTile(
          value: _autoAnswer,
          onChanged: (v) => setState(() => _autoAnswer = v),
          title: Text(AppI18n.t('Auto-Answer Calls', 'الرد التلقائي على المكالمات')),
          subtitle: Text(AppI18n.t('Android: Local Call Screening (free) • iOS: Twilio', 'أندرويد: فحص المكالمات محلياً مجاناً')),
        ),
        SwitchListTile(
          value: _autoReplyEmails,
          onChanged: (v) => setState(() => _autoReplyEmails = v),
          title: Text(AppI18n.t('Auto-Respond to Emails', 'الرد التلقائي على البريد')),
          subtitle: Text(AppI18n.t('Off = Pop-up approval prompt before sending', 'إيقاف = تأكيد قبل الإرسال')),
        ),
        SwitchListTile(
          value: _autoReplyMessages,
          onChanged: (v) => setState(() => _autoReplyMessages = v),
          title: Text(AppI18n.t('Auto-Respond to Messages', 'الرد التلقائي على الرسائل')),
          subtitle: Text(AppI18n.t('Off = Pop-up approval prompt before sending', 'إيقاف = تأكيد قبل الإرسال')),
        ),
        SwitchListTile(
          value: _appLockEnabled,
          onChanged: (v) => setState(() => _appLockEnabled = v),
          title: Text(AppI18n.t('Biometric / PIN App Lock', 'قفل التطبيق بالبصمة / الرمز')),
          subtitle: Text(AppI18n.t('Locks UI while background sync stays active', 'يقفل الواجهة مع استمرار المزامنة في الخلفية')),
        ),
        SwitchListTile(
          value: _piiMaskingEnabled,
          onChanged: (v) => setState(() => _piiMaskingEnabled = v),
          title: Text(AppI18n.t('Mask Personal & Business Info Before AI', 'إخفاء البيانات الشخصية والتجارية قبل الذكاء الاصطناعي')),
          subtitle: Text(AppI18n.t('Redacts emails, phones, IBAN, CR, VAT, IDs, company & personal names', 'يخفي البريد، الجوال، الآيبان، السجل، الضريبة، الهوية، وأسماء الشركات والأشخاص')),
        ),
        TextField(
          controller: _confidentialCtrl,
          decoration: InputDecoration(
            labelText: AppI18n.t('Extra Company / Confidential Words to Mask (comma-separated)', 'أسماء شركات أو كلمات سرية إضافية للإخفاء (بفواصل)'),
            hintText: 'e.g. Acme Trading, Project Falcon',
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          value: _voiceEnabled,
          onChanged: (v) => setState(() => _voiceEnabled = v),
          title: Text(AppI18n.t('Speak Replies Aloud (Voice)', 'نطق الردود بالصوت')),
          subtitle: Text(AppI18n.t('Uses PC Kokoro/Piper, ChatGPT voice, or device TTS', 'يستخدم أصوات الخادم المحلي أو ChatGPT أو صوت الجهاز')),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: VoiceService.openAiVoices.contains(_openAiVoice)
                    ? _openAiVoice
                    : 'nova',
                decoration: InputDecoration(
                  labelText: AppI18n.t('ChatGPT Voice (OpenAI TTS)', 'صوت ChatGPT'),
                  border: const OutlineInputBorder(),
                ),
                items: VoiceService.openAiVoices
                    .map((v) => DropdownMenuItem(value: v, child: Text(v)))
                    .toList(),
                onChanged: (v) => setState(() => _openAiVoice = v ?? 'nova'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () async {
                await VoiceService.setOpenAiVoice(_openAiVoice);
                await VoiceService.speak(
                  AppI18n.t('Hello! Personaa voice is ready.', 'مرحباً! صوت بيرسونا جاهز.'),
                  vault: widget.api.local.vault,
                  force: true,
                );
              },
              icon: const Icon(Icons.volume_up),
              label: Text(AppI18n.t('Test', 'تجربة')),
            ),
          ],
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: const ['', 'ar-SA', 'en-US'].contains(_speechLang)
              ? _speechLang
              : '',
          decoration: InputDecoration(
            labelText: AppI18n.t('Voice Command Listening Language (Mic)', 'لغة الاستماع للأوامر الصوتية (الميكروفون)'),
            border: const OutlineInputBorder(),
          ),
          items: [
            DropdownMenuItem(value: '', child: Text(AppI18n.t('Auto (Phone Default)', 'تلقائي (لغة الجهاز)'))),
            const DropdownMenuItem(value: 'ar-SA', child: Text('العربية (السعودية)')),
            const DropdownMenuItem(value: 'en-US', child: Text('English (US)')),
          ],
          onChanged: (v) => setState(() => _speechLang = v ?? ''),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _voicePhraseCtrl,
          obscureText: true,
          decoration: InputDecoration(
            labelText: AppI18n.t('Voice Security Passphrase (optional)', 'كلمة أمان الأوامر الصوتية (اختياري)'),
            helperText: AppI18n.t(
              'Protects sensitive voice commands (Android speech popup does not check voice tone)',
              'تحمي الأوامر الحساسة بكلمة سرية',
            ),
          ),
        ),
        const SizedBox(height: 12),
        TextField(controller: _cityCtrl, decoration: InputDecoration(labelText: AppI18n.t('City (Weather & Prayer)', 'المدينة (الطقس والصلاة)'))),
        TextField(controller: _countryCtrl, decoration: InputDecoration(labelText: AppI18n.t('Country', 'الدولة'))),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _assistantStyle,
          decoration: InputDecoration(
            labelText: AppI18n.t('Assistant Style / Personality', 'شخصية وأسلوب المساعد'),
            border: const OutlineInputBorder(),
          ),
          items: [
            DropdownMenuItem(value: 'mate', child: Text(AppI18n.t('Friendly Mate (Warm Buddy)', 'صديق ودود'))),
            DropdownMenuItem(value: 'coach', child: Text(AppI18n.t('Strict Coach (Accountability)', 'مدرب صارم'))),
            DropdownMenuItem(value: 'executive', child: Text(AppI18n.t('Executive Secretary (Formal)', 'سكرتير تنفيذي رسمي'))),
            DropdownMenuItem(value: 'calm', child: Text(AppI18n.t('Calm Mentor (Mindful)', 'مرشد هادئ'))),
          ],
          onChanged: (v) => setState(() => _assistantStyle = v ?? 'mate'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _backendCtrl,
          decoration: InputDecoration(
            labelText: AppI18n.t('PC Server / Cloud URL (blank = Standalone)', 'رابط خادم الكمبيوتر (اتركه فارغاً للتشغيل المستقل)'),
            hintText: 'e.g. https://personaa.yourdomain.com',
          ),
        ),
        TextField(
          controller: _tokenCtrl,
          obscureText: true,
          decoration: InputDecoration(
            labelText: AppI18n.t('PC Server API Token (X-PA-Token, optional)', 'رمز أمان خادم الكمبيوتر (X-PA-Token)'),
          ),
        ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: () async {
            await widget.api.saveConnectionSettings(
              _backendCtrl.text,
              token: _tokenCtrl.text,
            );
            final res = await widget.api.testBackendConnection();
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text((res['detail'] ?? 'Done').toString())),
            );
          },
          icon: const Icon(Icons.cloud_done),
          label: Text(AppI18n.t('Test PC Server Connection', 'اختبار الاتصال بخادم الكمبيوتر')),
        ),
        if (_kokoroVoices.isNotEmpty) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _kokoroVoices.any((v) => v['id'] == _kokoroVoice)
                ? _kokoroVoice
                : _kokoroVoices.first['id'],
            decoration: const InputDecoration(
              labelText: 'Kokoro AI Voice',
              border: OutlineInputBorder(),
            ),
            items: _kokoroVoices
                .map(
                  (v) => DropdownMenuItem(
                    value: v['id'],
                    child: Text('${v['label']} (${v['id']})'),
                  ),
                )
                .toList(),
            onChanged: (v) => setState(() => _kokoroVoice = v ?? 'af_heart'),
          ),
        ],
        const Divider(height: 24),
        TextField(
          controller: _geminiCtrl,
          obscureText: true,
          decoration: InputDecoration(
            labelText: _geminiSet ? 'Gemini API Key (leave blank to keep)' : 'Gemini API Key',
          ),
        ),
        TextField(
          controller: _openAiCtrl,
          obscureText: true,
          decoration: InputDecoration(
            labelText: _openaiSet
                ? 'OpenAI API Key (ChatGPT + Neural Voice, leave blank to keep)'
                : 'OpenAI API Key (optional, enables ChatGPT + Neural Voice)',
          ),
        ),
        TextField(
          controller: _twilioSidCtrl,
          decoration: const InputDecoration(labelText: 'Twilio Account SID (optional)'),
        ),
        TextField(
          controller: _twilioTokenCtrl,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Twilio Auth Token (optional)'),
        ),
        TextField(
          controller: _twilioNumCtrl,
          decoration: const InputDecoration(labelText: 'Twilio Phone Number (optional)'),
        ),
        const Divider(height: 24),
        TextField(
          controller: _haUrlCtrl,
          decoration: const InputDecoration(
            labelText: 'Smart Home Hub URL (Home Assistant, optional)',
            helperText: 'Connects TV, AC, Fridge, Air Purifier, Locks & Cars',
          ),
        ),
        TextField(
          controller: _haTokenCtrl,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Home Assistant Token (optional)',
          ),
        ),
        const Divider(height: 24),
        Text(
          AppI18n.t(
            'Email Sync & Direct Send (Gmail / Outlook / Work IMAP)',
            'مزامنة وإرسال البريد (Gmail / Outlook / IMAP)',
          ),
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          children: [
            ActionChip(
              label: Text(AppI18n.t('Gmail Preset', 'إعداد Gmail')),
              onPressed: () => setState(() {
                _emailImapCtrl.text = 'imap.gmail.com';
                _emailSmtpCtrl.text = 'smtp.gmail.com';
              }),
            ),
            ActionChip(
              label: Text(AppI18n.t('Outlook / O365 Preset', 'إعداد Outlook')),
              onPressed: () => setState(() {
                _emailImapCtrl.text = 'outlook.office365.com';
                _emailSmtpCtrl.text = 'smtp.office365.com';
              }),
            ),
            if (widget.sync != null)
              ActionChip(
                label: Text(AppI18n.t('Connect Google / Gmail (OAuth)', 'ربط Google / Gmail')),
                onPressed: () async {
                  final err = await widget.sync!.connectGmail();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(err ?? AppI18n.t('Gmail connected & synced!', 'تم ربط ومزامنة Gmail!'))),
                  );
                },
              ),
            ActionChip(
              avatar: const Icon(Icons.vpn_key, size: 16),
              label: Text(AppI18n.t('Get Gmail 16-Char App Password', 'إنشاء كلمة مرور تطبيقات Gmail')),
              onPressed: () async {
                final uri = Uri.parse('https://myaccount.google.com/apppasswords');
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              },
            ),
          ],
        ),
        TextField(
          controller: _emailUserCtrl,
          decoration: InputDecoration(
            labelText: _emailSet
                ? '${AppI18n.t('Email Account', 'البريد الإلكتروني')} (${_emailUserCtrl.text})'
                : AppI18n.t('Email Address (for IMAP/SMTP)', 'البريد الإلكتروني (IMAP/SMTP)'),
          ),
        ),
        TextField(
          controller: _emailPassCtrl,
          obscureText: true,
          decoration: InputDecoration(
            labelText: _emailSet
                ? AppI18n.t('Email App Password (leave blank to keep)', 'كلمة مرور التطبيقات (اتركها فارغة للحفظ)')
                : AppI18n.t('Email App Password', 'كلمة مرور التطبيقات (App Password)'),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _emailImapCtrl,
                decoration: InputDecoration(labelText: AppI18n.t('IMAP Host', 'خادم IMAP')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _emailSmtpCtrl,
                decoration: InputDecoration(labelText: AppI18n.t('SMTP Host', 'خادم SMTP')),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () async {
            await _save();
            final res = await widget.api.syncEmailImap();
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text((res['detail'] ?? 'Done').toString())),
            );
          },
          icon: const Icon(Icons.mark_email_read),
          label: Text(AppI18n.t('Save & Sync All Unread Emails Now', 'حفظ ومزامنة كل الرسائل غير المقروءة')),
        ),
        const SizedBox(height: 16),
        FilledButton(onPressed: _save, child: Text(AppI18n.t('Save Settings', 'حفظ الإعدادات'))),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () async {
            final ok = await widget.device.requestCorePermissions();
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(ok
                    ? AppI18n.t('Permissions granted', 'تم منح الأذونات')
                    : AppI18n.t('Some permissions denied', 'بعض الأذونات غير ممنوحة')),
              ),
            );
          },
          child: Text(AppI18n.t('Grant Contacts, Calendar & Phone Permissions', 'منح أذونات جهات الاتصال والتقويم والهاتف')),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () async {
            const ch = MethodChannel('personal_assistant/notifications');
            try {
              await ch.invokeMethod('openAppDetailsSettings');
            } catch (_) {}
          },
          child: Text(AppI18n.t('1. App Info -> Allow Restricted Settings (if blocked)', '١. معلومات التطبيق -> السماح بالإعدادات المقيدة')),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () async {
            const ch = MethodChannel('personal_assistant/notifications');
            try {
              await ch.invokeMethod('openNotificationAccessSettings');
            } on MissingPluginException {
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Notification reader is available on Android only.'),
                ),
              );
            }
          },
          child: Text(
            '${AppI18n.t('2. Enable WhatsApp / SMS / Email Reader', '٢. تفعيل قارئ واتساب والبريد والإشعارات')} (${_notifAccessEnabled ? 'ON' : 'OFF'})',
          ),
        ),
        const Divider(height: 24),
        OutlinedButton.icon(
          onPressed: _showLifestyleMemory,
          icon: const Icon(Icons.psychology),
          label: Text(AppI18n.t('View Learned Lifestyle Memory', 'عرض ذاكرة نمط الحياة المتعلمة')),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _exportBackup,
          icon: const Icon(Icons.cloud_upload),
          label: Text(AppI18n.t('Export Encrypted Backup (Google Drive / iCloud)', 'تصدير نسخة احتياطية مشفرة')),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _restoreBackup,
          icon: const Icon(Icons.cloud_download),
          label: Text(AppI18n.t('Restore Encrypted Backup', 'استعادة نسخة احتياطية مشفرة')),
        ),
      ],
    );
  }
}
