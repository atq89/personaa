import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import '../services/api_client.dart';
import '../services/device_bridge.dart';
import 'setup_wizard_screen.dart';

class SettingsScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge device;

  const SettingsScreen({super.key, required this.api, required this.device});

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
  final _geminiCtrl = TextEditingController();
  final _twilioSidCtrl = TextEditingController();
  final _twilioTokenCtrl = TextEditingController();
  final _twilioNumCtrl = TextEditingController();
  bool _autoAnswer = true;
  bool _autoReplyEmails = false;
  bool _autoReplyMessages = false;
  bool _geminiSet = false;
  bool _twilioSet = false;
  bool _loading = true;
  String _kokoroVoice = 'af_heart';
  List<Map<String, String>> _kokoroVoices = [];

  @override
  void initState() {
    super.initState();
    _backendCtrl.text = widget.api.baseUrl;
    _load();
  }

  Future<void> _load() async {
    try {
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
        _geminiSet = p.geminiApiKeySet;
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
    await widget.api.saveConnectionSettings(_backendCtrl.text);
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
      'kokoro_voice': _kokoroVoice,
    };
    if (_geminiCtrl.text.trim().isNotEmpty) {
      payload['gemini_api_key'] = _geminiCtrl.text.trim();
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
      await widget.api.updateProfile(payload);
      _geminiCtrl.clear();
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
          label: const Text('Run Guided Setup Wizard'),
        ),
        const Divider(height: 24),
        TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'Your Name')),
        TextField(controller: _emailCtrl, decoration: const InputDecoration(labelText: 'Email Address')),
        TextField(controller: _phoneCtrl, decoration: const InputDecoration(labelText: 'Phone Number')),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _sleepStartCtrl,
                decoration: const InputDecoration(labelText: 'Sleep Start (HH:MM)'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _sleepEndCtrl,
                decoration: const InputDecoration(labelText: 'Sleep End (HH:MM)'),
              ),
            ),
          ],
        ),
        SwitchListTile(
          value: _autoAnswer,
          onChanged: (v) => setState(() => _autoAnswer = v),
          title: const Text('Auto-Answer Calls'),
          subtitle: const Text('Android: Local Call Screening (free) • iOS: Twilio'),
        ),
        SwitchListTile(
          value: _autoReplyEmails,
          onChanged: (v) => setState(() => _autoReplyEmails = v),
          title: const Text('Auto-Respond to Emails'),
          subtitle: const Text('Off = Pop-up approval prompt before sending'),
        ),
        SwitchListTile(
          value: _autoReplyMessages,
          onChanged: (v) => setState(() => _autoReplyMessages = v),
          title: const Text('Auto-Respond to Messages'),
          subtitle: const Text('Off = Pop-up approval prompt before sending'),
        ),
        TextField(controller: _cityCtrl, decoration: const InputDecoration(labelText: 'City (Weather & Prayer)')),
        TextField(controller: _countryCtrl, decoration: const InputDecoration(labelText: 'Country')),
        TextField(controller: _backendCtrl, decoration: const InputDecoration(labelText: 'Backend URL')),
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
        const SizedBox(height: 16),
        FilledButton(onPressed: _save, child: const Text('Save Settings')),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: () async {
            final ok = await widget.device.requestCorePermissions();
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(ok ? 'Permissions granted' : 'Some permissions denied'),
              ),
            );
          },
          child: const Text('Grant Contacts, Calendar & Phone Permissions'),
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
          child: const Text('Enable WhatsApp / SMS / Teams Reader (Android)'),
        ),
      ],
    );
  }
}
