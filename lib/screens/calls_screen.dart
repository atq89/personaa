import 'package:material_ui/material_ui.dart';
import '../models/assistant_models.dart';
import '../services/api_client.dart';
import '../services/device_bridge.dart';
import '../services/voice_service.dart';

class CallsScreen extends StatefulWidget {
  final ApiClient api;
  final DeviceBridge? device;

  const CallsScreen({super.key, required this.api, this.device});

  @override
  State<CallsScreen> createState() => _CallsScreenState();
}

class _CallsScreenState extends State<CallsScreen> {
  List<CallLogEntry> _calls = [];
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
      final list = await widget.api.fetchCalls();
      if (!mounted) return;
      setState(() {
        _calls = list;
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

  Future<void> _startFreeCall() async {
    final callSid = 'free_${DateTime.now().millisecondsSinceEpoch}';
    final speechCtrl = TextEditingController();
    final log = <String>[];
    final first = await widget.api.freeCallTurn(
      callSid: callSid,
      callerNumber: 'In-App Caller',
      speech: '',
    );
    log.add('Assistant: ${first['say']}');
    VoiceService.speak(
      (first['say'] ?? '').toString(),
      vault: widget.api.local.vault,
    );
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Free AI Call (No Twilio)'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    child: Text(log.join('\n\n')),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: speechCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Caller says...',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (widget.device != null)
              IconButton(
                tooltip: 'Speak by Voice',
                onPressed: () async {
                  final spoken = await widget.device!.listenVoiceCommand(
                    prompt: 'Speak as caller...',
                  );
                  if (spoken.isEmpty) return;
                  log.add('Caller: $spoken');
                  setLocal(() {});
                  final res = await widget.api.freeCallTurn(
                    callSid: callSid,
                    callerNumber: 'In-App Caller',
                    speech: spoken,
                  );
                  log.add('Assistant: ${res['say']}');
                  VoiceService.speak(
                    (res['say'] ?? '').toString(),
                    vault: widget.api.local.vault,
                  );
                  setLocal(() {});
                },
                icon: const Icon(Icons.mic),
              ),
            TextButton(
              onPressed: () {
                VoiceService.stop();
                Navigator.pop(ctx);
              },
              child: const Text('Hang Up'),
            ),
            FilledButton(
              onPressed: () async {
                final text = speechCtrl.text.trim();
                if (text.isEmpty) return;
                speechCtrl.clear();
                log.add('Caller: $text');
                final res = await widget.api.freeCallTurn(
                  callSid: callSid,
                  callerNumber: 'In-App Caller',
                  speech: text,
                );
                log.add('Assistant: ${res['say']}');
                VoiceService.speak(
                  (res['say'] ?? '').toString(),
                  vault: widget.api.local.vault,
                );
                setLocal(() {});
              },
              child: const Text('Speak'),
            ),
          ],
        ),
      ),
    );
    VoiceService.stop();
    await widget.api.hangUpCall(callSid);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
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
              : _calls.isEmpty
                  ? RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        children: const [
                          Padding(
                            padding: EdgeInsets.all(32),
                            child: Center(
                              child: Text(
                                'No AI-answered calls yet.\nTap "Free AI Call" below to test for free without Twilio.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        itemCount: _calls.length,
                        itemBuilder: (ctx, i) {
                          final c = _calls[i];
                          return Card(
                            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            child: ExpansionTile(
                              leading: const Icon(Icons.phone_in_talk),
                              title: Text(c.callerNumber),
                              subtitle: Text('${c.startedAt}  •  ${c.status}'),
                              trailing: c.appointmentId != null
                                  ? const Chip(label: Text('Booked'))
                                  : null,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      c.transcript.isEmpty
                                          ? 'No transcript recorded.'
                                          : c.transcript,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _startFreeCall,
        icon: const Icon(Icons.call),
        label: const Text('Free AI Call'),
      ),
    );
  }
}
