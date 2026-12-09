import 'package:material_ui/material_ui.dart';
import 'screens/agent_screen.dart';
import 'screens/calls_screen.dart';
import 'screens/goals_screen.dart';
import 'screens/inbox_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/setup_wizard_screen.dart';
import 'services/api_client.dart';
import 'services/auto_sync_service.dart';
import 'services/device_bridge.dart';
import 'widgets/personaa_logo.dart';

void main() {
  runApp(const PersonalAssistantApp());
}

class PersonalAssistantApp extends StatelessWidget {
  const PersonalAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Personaa',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        useMaterial3: true,
        cardTheme: const CardThemeData(
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(14)),
          ),
        ),
      ),
      home: const AssistantShell(),
    );
  }
}

class AssistantShell extends StatefulWidget {
  const AssistantShell({super.key});

  @override
  State<AssistantShell> createState() => _AssistantShellState();
}

class _AssistantShellState extends State<AssistantShell> {
  int _index = 0;
  bool _ready = false;
  bool _needsSetup = false;
  final ApiClient _api = ApiClient();
  final DeviceBridge _device = DeviceBridge();
  late final AutoSyncService _sync = AutoSyncService(api: _api, device: _device);

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _sync.stop();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await _api.loadSavedSettings();
    try {
      final profile = await _api.fetchProfile();
      if (!mounted) return;
      setState(() {
        _needsSetup = !profile.setupCompleted;
        _ready = true;
      });
      if (!_needsSetup) {
        _sync.start();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _needsSetup = true;
        _ready = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_needsSetup) {
      return SetupWizardScreen(
        api: _api,
        device: _device,
        onFinished: () {
          setState(() => _needsSetup = false);
          _sync.start();
        },
      );
    }

    final pages = [
      AgentScreen(api: _api),
      InboxScreen(api: _api, device: _device),
      CallsScreen(api: _api),
      GoalsScreen(api: _api),
      SettingsScreen(api: _api, device: _device),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const PersonaaLogo(size: 30),
        actions: [
          ValueListenableBuilder<String>(
            valueListenable: _sync.statusText,
            builder: (_, status, _) => TextButton.icon(
              onPressed: _sync.syncNow,
              icon: const Icon(Icons.sync, size: 18),
              label: Text(status),
            ),
          ),
        ],
      ),
      body: pages[_index],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.smart_toy), label: 'Agent'),
          NavigationDestination(icon: Icon(Icons.inbox), label: 'Inbox'),
          NavigationDestination(icon: Icon(Icons.call), label: 'Calls'),
          NavigationDestination(icon: Icon(Icons.flag), label: 'Goals'),
          NavigationDestination(icon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}
