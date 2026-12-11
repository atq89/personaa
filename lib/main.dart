import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'screens/agent_screen.dart';
import 'screens/calendar_screen.dart';
import 'screens/calls_screen.dart';
import 'screens/goals_screen.dart';
import 'screens/inbox_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/setup_wizard_screen.dart';
import 'models/assistant_models.dart';
import 'services/api_client.dart';
import 'services/app_i18n.dart';
import 'services/auto_sync_service.dart';
import 'services/device_bridge.dart';
import 'services/voice_assistant.dart';
import 'widgets/personaa_logo.dart';

void main() {
  runApp(const PersonalAssistantApp());
}

class PersonalAssistantApp extends StatelessWidget {
  const PersonalAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: AppI18n.lang,
      builder: (_, _, _) => MaterialApp(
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
        builder: (ctx, child) => Directionality(
          textDirection: AppI18n.direction,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const AssistantShell(),
      ),
    );
  }
}

class AssistantShell extends StatefulWidget {
  const AssistantShell({super.key});

  @override
  State<AssistantShell> createState() => _AssistantShellState();
}

class _AssistantShellState extends State<AssistantShell>
    with WidgetsBindingObserver {
  int _index = 0;
  bool _ready = false;
  bool _needsSetup = false;
  bool _locked = false;
  bool _appLockEnabled = true;
  String? _lockError;
  final LocalAuthentication _auth = LocalAuthentication();
  final ApiClient _api = ApiClient();
  final DeviceBridge _device = DeviceBridge();
  AssistantMessage? _pendingCriticalMsg;
  int _pendingCriticalCount = 0;
  late final AutoSyncService _sync = AutoSyncService(
    api: _api,
    device: _device,
    onCriticalAlert: (msg, count) {
      if (!mounted) return;
      if (_locked) {
        _pendingCriticalMsg = msg;
        _pendingCriticalCount = count;
        return;
      }
      VoiceAssistant.runInteractiveCriticalFlow(
        context,
        api: _api,
        device: _device,
        msg: msg,
        totalCount: count,
      );
    },
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sync.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _appLockEnabled && !_needsSetup) {
      if (mounted) setState(() => _locked = true);
    } else if (state == AppLifecycleState.resumed && _locked) {
      _unlock();
    }
  }

  Future<void> _unlock() async {
    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) {
        if (mounted) setState(() => _locked = false);
        return;
      }
      final ok = await _auth.authenticate(
        localizedReason: 'Unlock Personaa to view your messages, calls, and devices',
        options: const AuthenticationOptions(biometricOnly: false, stickyAuth: true),
      );
      if (ok && mounted) {
        final pendingMsg = _pendingCriticalMsg;
        final pendingCount = _pendingCriticalCount;
        setState(() {
          _locked = false;
          _lockError = null;
          _pendingCriticalMsg = null;
          _pendingCriticalCount = 0;
        });
        if (pendingMsg != null) {
          VoiceAssistant.runInteractiveCriticalFlow(
            context,
            api: _api,
            device: _device,
            msg: pendingMsg,
            totalCount: pendingCount,
          );
        }
      }
    } on MissingPluginException {
      if (mounted) setState(() => _locked = false);
    } on PlatformException catch (e) {
      if (!mounted) return;
      if (e.code == 'NotAvailable' || e.code == 'NotEnrolled' || e.code == 'PasscodeNotSet') {
        setState(() => _locked = false);
      } else {
        setState(() => _lockError = e.message ?? e.code);
      }
    }
  }

  Future<void> _bootstrap() async {
    await AppI18n.load();
    await _api.loadSavedSettings();
    await _device.requestMissingPermissions();
    try {
      final profile = await _api.fetchProfile();
      if (!mounted) return;
      _appLockEnabled = profile.appLockEnabled;
      setState(() {
        _needsSetup = !profile.setupCompleted;
        _locked = profile.setupCompleted && profile.appLockEnabled;
        _ready = true;
      });
      if (!_needsSetup) {
        _sync.start();
        if (_locked) {
          _unlock();
        }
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
          setState(() {
            _needsSetup = false;
            _locked = false;
          });
          _sync.start();
        },
      );
    }
    if (_locked) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const PersonaaLogo(size: 56),
                const SizedBox(height: 16),
                Text(
                  AppI18n.t(
                    'Personaa is locked.\nBackground call & message sync remains active.',
                    'تطبيق بيرسونا مقفل.\nالمزامنة في الخلفية ما زالت نشطة.',
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _unlock,
                  icon: const Icon(Icons.lock_open),
                  label: Text(
                    AppI18n.t(
                      'Unlock with Biometrics / PIN',
                      'فتح بالبصمة / رمز الهاتف',
                    ),
                  ),
                ),
                if (_lockError != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _lockError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    final pages = [
      AgentScreen(api: _api, device: _device),
      InboxScreen(api: _api, device: _device, sync: _sync),
      CallsScreen(api: _api, device: _device, sync: _sync),
      CalendarScreen(api: _api, device: _device, sync: _sync),
      GoalsScreen(api: _api),
      SettingsScreen(api: _api, device: _device, sync: _sync),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const PersonaaLogo(size: 30),
        actions: [
          IconButton(
            tooltip: AppI18n.t('Quick Voice Command', 'أمر صوتي سريع'),
            onPressed: () => VoiceAssistant.runQuickVoiceCommand(
              context,
              api: _api,
              device: _device,
            ),
            icon: const Icon(Icons.mic),
          ),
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
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.smart_toy),
            label: AppI18n.t('Agent', 'المساعد'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.inbox),
            label: AppI18n.t('Inbox', 'الرسائل'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.call),
            label: AppI18n.t('Calls', 'المكالمات'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.calendar_month),
            label: AppI18n.t('Calendar', 'التقويم'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.flag),
            label: AppI18n.t('Goals', 'الأهداف'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings),
            label: AppI18n.t('Settings', 'الإعدادات'),
          ),
        ],
      ),
    );
  }
}
