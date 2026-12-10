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
  String? _serverTestMsg;
  Map<String, bool> _permStatus = {
    'Contacts': false,
    'Calendar': false,
    'Phone': false,
    'Location': false,
    'Notifications': false,
    'Nearby': false,
  };

  final _backendCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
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
  String _assistantStyle = 'mate';

  @override
  void initState() {
    super.initState();
    _backendCtrl.text = widget.api.baseUrl;
    _tokenCtrl.text = widget.api.apiToken;
    _checkAndPromptPermissions();
  }

  Future<void> _checkAndPromptPermissions() async {
    final status = await widget.device.requestMissingPermissions();
    if (!mounted) return;
    setState(() => _permStatus = status);
  }

  Future<void> _testServer() async {
    await widget.api.saveConnectionSettings(_backendCtrl.text, token: _tokenCtrl.text);
    setState(() => _serverTestMsg = 'Checking PC server...');
    final res = await widget.api.testBackendConnection();
    if (!mounted) return;
    setState(() => _serverTestMsg = (res['detail'] ?? 'Done').toString());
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
      await widget.api.saveConnectionSettings(_backendCtrl.text, token: _tokenCtrl.text);
      final payload = <String, dynamic>{
        'name': _nameCtrl.text.trim().isEmpty ? 'User' : _nameCtrl.text.trim(),
        'email': _emailCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim(),
        'city': _cityCtrl.text.trim(),
        'country': _countryCtrl.text.trim(),
        'sleep_start': _sleepStartCtrl.text.trim(),
        'sleep_end': _sleepEndCtrl.text.trim(),
        'auto_answer_calls': _autoAnswer ? 1 : 0,
        'assistant_style': _assistantStyle,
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
      await widget.api.saveLocalGeminiKey(_geminiCtrl.text);
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved locally. Start run_backend.bat on PC to sync ($e).'),
        ),
      );
      widget.onFinished();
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
            title: const Text('Privacy, Permissions & Profile'),
            isActive: _step >= 0,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Card(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: const Padding(
                    padding: EdgeInsets.all(10),
                    child: Text(
                      'Privacy Disclosure: Personaa uses Contacts, Calendar, Phone, '
                      'Location, Notifications, and Nearby Devices solely to identify callers, '
                      'schedule appointments outside sleeping hours, find nearby tracks/places, '
                      'and summarize messages. All records are AES-256-GCM encrypted on your '
                      'device, and personal identifiers are masked before AI requests.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: _permStatus.entries
                      .map(
                        (e) => Chip(
                          avatar: Icon(
                            e.value ? Icons.check_circle : Icons.warning_amber,
                            size: 16,
                          ),
                          label: Text('${e.key}: ${e.value ? "Granted" : "Missing"}'),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 6),
                OutlinedButton(
                  onPressed: _checkAndPromptPermissions,
                  child: const Text('Grant Missing Permissions'),
                ),
                const SizedBox(height: 8),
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
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _assistantStyle,
                  decoration: const InputDecoration(
                    labelText: 'Assistant Style',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'mate', child: Text('Friendly Mate')),
                    DropdownMenuItem(value: 'coach', child: Text('Strict Coach')),
                    DropdownMenuItem(value: 'executive', child: Text('Executive Secretary')),
                    DropdownMenuItem(value: 'calm', child: Text('Calm Mentor')),
                  ],
                  onChanged: (v) => setState(() => _assistantStyle = v ?? 'mate'),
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
            title: const Text('Private PC Server & Calls (Optional)'),
            isActive: _step >= 2,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Leave blank to run standalone on your phone, OR enter your '
                  'PC Server URL (running Ollama + Kokoro) to use your own local AI privately from anywhere.',
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => _openUrl('https://www.twilio.com/try-twilio'),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Create Twilio Account'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _backendCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Private PC Server URL (Ollama + Kokoro, blank = Standalone)',
                  ),
                ),
                TextField(
                  controller: _tokenCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'PC Server API Token (X-PA-Token)',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: _testServer,
                      child: const Text('Test Server'),
                    ),
                    const SizedBox(width: 10),
                    if (_serverTestMsg != null)
                      Expanded(child: Text(_serverTestMsg!)),
                  ],
                ),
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
