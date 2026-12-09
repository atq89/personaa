import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_client.dart';
import '../services/device_bridge.dart';
import '../widgets/personaa_logo.dart';

class SetupWizardScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge device;
  final VoidCallback onFinished;

  const SetupWizardScreen({
    super.key,
    required this.api,
    required this.device,
    required this.onFinished,
  });

  @override
  State<SetupWizardScreen> createState() => _SetupWizardScreenState();
}

class _SetupWizardScreenState extends State<SetupWizardScreen> {
  int _step = 0;
  bool _saving = false;
  String? _geminiTestMsg;

  final _backendCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _cityCtrl = TextEditingController(text: 'Riyadh');
  final _countryCtrl = TextEditingController(text: 'Saudi Arabia');

  final _geminiCtrl = TextEditingController();
  final _twilioSidCtrl = TextEditingController();
  final _twilioTokenCtrl = TextEditingController();
  final _twilioNumberCtrl = TextEditingController();

  final _sleepStartCtrl = TextEditingController(text: '23:00');
  final _sleepEndCtrl = TextEditingController(text: '07:00');
  bool _autoAnswer = true;

  @override
  void initState() {
    super.initState();
    _backendCtrl.text = widget.api.baseUrl;
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _testGemini() async {
    await widget.api.saveConnectionSettings(_backendCtrl.text);
    setState(() => _geminiTestMsg = 'Testing...');
    try {
      final res = await widget.api.testGeminiKey(_geminiCtrl.text);
      if (!mounted) return;
      setState(() => _geminiTestMsg = (res['detail'] ?? 'Done').toString());
    } catch (e) {
      if (!mounted) return;
      setState(() => _geminiTestMsg = 'Connection error: $e');
    }
  }

  Future<void> _finish() async {
    setState(() => _saving = true);
    try {
      await widget.api.saveConnectionSettings(_backendCtrl.text);
      final payload = <String, dynamic>{
        'name': _nameCtrl.text.trim().isEmpty ? 'User' : _nameCtrl.text.trim(),
        'email': _emailCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim(),
        'city': _cityCtrl.text.trim(),
        'country': _countryCtrl.text.trim(),
        'sleep_start': _sleepStartCtrl.text.trim(),
        'sleep_end': _sleepEndCtrl.text.trim(),
        'auto_answer_calls': _autoAnswer ? 1 : 0,
        'setup_completed': 1,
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
      if (_twilioNumberCtrl.text.trim().isNotEmpty) {
        payload['twilio_phone_number'] = _twilioNumberCtrl.text.trim();
      }
      await widget.api.updateProfile(payload);
      if (!mounted) return;
      widget.onFinished();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not save to server: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const PersonaaLogo(size: 28),
        actions: [
          TextButton(
            onPressed: widget.onFinished,
            child: const Text('Skip'),
          ),
        ],
      ),
      body: Stepper(
        currentStep: _step,
        onStepContinue: () {
          if (_step < 3) {
            setState(() => _step += 1);
          } else if (!_saving) {
            _finish();
          }
        },
        onStepCancel: () {
          if (_step > 0) setState(() => _step -= 1);
        },
        steps: [
          Step(
            title: const Text('Server & Your Profile'),
            isActive: _step >= 0,
            content: Column(
              children: [
                TextField(
                  controller: _backendCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Backend Server URL',
                    helperText: 'Emulator: http://10.0.2.2:8000 | Phone: http://<PC-IP>:8000',
                  ),
                ),
                TextField(
                  controller: _nameCtrl,
                  decoration: const InputDecoration(labelText: 'Your Name'),
                ),
                TextField(
                  controller: _emailCtrl,
                  decoration: const InputDecoration(labelText: 'Your Email Address'),
                ),
                TextField(
                  controller: _phoneCtrl,
                  decoration: const InputDecoration(labelText: 'Your Phone Number'),
                ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _cityCtrl,
                        decoration: const InputDecoration(labelText: 'City'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _countryCtrl,
                        decoration: const InputDecoration(labelText: 'Country'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Step(
            title: const Text('Free AI Model (Gemini API Key)'),
            isActive: _step >= 1,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '1. Tap below to open Google AI Studio and sign in.\n'
                  '2. Click "Create API key" (free tier).\n'
                  '3. Paste the key below:',
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => _openUrl('https://aistudio.google.com/app/apikey'),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Get Free Gemini API Key'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _geminiCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Gemini API Key',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: _testGemini,
                      child: const Text('Test Key'),
                    ),
                    const SizedBox(width: 12),
                    if (_geminiTestMsg != null)
                      Expanded(child: Text(_geminiTestMsg!)),
                  ],
                ),
              ],
            ),
          ),
          Step(
            title: const Text('AI Call Answering (Twilio - Optional)'),
            isActive: _step >= 2,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'To let your assistant answer missed/declined calls on iOS & Android, '
                  'create a free Twilio trial account and forward unanswered calls to your Twilio number.',
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => _openUrl('https://www.twilio.com/try-twilio'),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Create Twilio Account'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _twilioSidCtrl,
                  decoration: const InputDecoration(labelText: 'Twilio Account SID'),
                ),
                TextField(
                  controller: _twilioTokenCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Twilio Auth Token'),
                ),
                TextField(
                  controller: _twilioNumberCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Twilio Phone Number (e.g. +1...)',
                  ),
                ),
              ],
            ),
          ),
          Step(
            title: const Text('Sleep Hours & Permissions'),
            isActive: _step >= 3,
            content: Column(
              children: [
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
                  title: const Text('Auto-Answer Forwarded Calls'),
                ),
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
                  child: const Text('Grant Contacts, Calendar & Phone Access'),
                ),
                if (_saving) const LinearProgressIndicator(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
