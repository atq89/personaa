import 'dart:io';

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'screens/agent_screen.dart';
import 'screens/calendar_screen.dart';
import 'screens/goals_screen.dart';
import 'screens/inbox_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/setup_wizard_screen.dart';
import 'screens/today_screen.dart';
import 'models/assistant_models.dart';
import 'services/api_client.dart';
import 'services/app_i18n.dart';
import 'services/auto_sync_service.dart';
import 'services/background_runner.dart';
import 'services/device_bridge.dart';
import 'services/shared_files.dart';
import 'services/voice_assistant.dart';
import 'widgets/personaa_logo.dart';
import 'widgets/ui_kit.dart';

void main() {
  runApp(const PersonalAssistantApp());
}

/// Started by the Android background service (a headless engine) after the app is closed; see BackgroundRunner.
@pragma('vm:entry-point')
Future<void> backgroundMain() => BackgroundRunner.run();

class PersonalAssistantApp extends StatelessWidget {
  const PersonalAssistantApp({super.key});

  static ThemeData _theme(Brightness b) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF3949AB),
      brightness: b,
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: b == Brightness.light
          ? const Color(0xFFF6F7FB)
          : scheme.surface,
      appBarTheme: AppBarThemeData(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 1,
        backgroundColor: b == Brightness.light ? const Color(0xFFF6F7FB) : scheme.surface,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: b == Brightness.light ? Colors.white : scheme.surfaceContainer,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.all(Radius.circular(18)),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: b == Brightness.light ? Colors.white : scheme.surfaceContainerHigh,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        indicatorColor: scheme.primaryContainer,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: AppI18n.lang,
      builder: (_, _, _) => MaterialApp(
        title: 'Personaa',
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: ThemeMode.system,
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
  /// Leaving the app briefly (voice input, WhatsApp, file picker, contacts)
  /// should not force a fingerprint every time; lock after this much time away.
  static const Duration _lockGrace = Duration(seconds: 60);

  int _index = 0;
  bool _ready = false;
  bool _needsSetup = false;
  bool _locked = false;
  bool _appLockEnabled = true;
  bool _authInProgress = false;
  DateTime? _pausedAt;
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

  bool _receiving = false;

  /// Documents shared to Personaa from other apps are sent on to the PC, then shown in the Assistant tab.
  Future<void> _receiveShared() async {
    if (_receiving || !mounted || !_ready || _needsSetup || _locked) return;
    _receiving = true;
    try {
      final files = await SharedFiles.take();
      if (files.isEmpty || !mounted) return;
      var any = false;
      for (final f in files) {
        try {
          if (_api.isStandalone) {
            Ui.toast(context, AppI18n.t('Sending files needs the PC server. Connect it in Settings first.', 'إرسال الملفات يحتاج خادم الكمبيوتر. اربطه من الإعدادات أولاً.'));
            break;
          }
          final bytes = await File(f.path).readAsBytes();
          final r = await _api.uploadDocument(f.name, bytes);
          AgentScreen.noteSharedFile(r);
          any = true;
        } catch (e) {
          AgentScreen.noteSharedFileFailed(f.name, e);
          any = true;
        } finally {
          try {
            await File(f.path).delete();
          } catch (_) {}
        }
      }
      if (any && mounted) _goTo(2);
    } finally {
      _receiving = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future<void>.delayed(const Duration(milliseconds: 700), _receiveShared);
    }
    if (_needsSetup || !_appLockEnabled || _authInProgress) return;
    if (state == AppLifecycleState.paused) {
      _pausedAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final away = _pausedAt == null ? Duration.zero : DateTime.now().difference(_pausedAt!);
      _pausedAt = null;
      if (_locked || away >= _lockGrace) {
        if (mounted) setState(() => _locked = true);
        _unlock();
      }
    }
  }

  Future<void> _unlock() async {
    if (_authInProgress) return;
    _authInProgress = true;
    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) {
        if (mounted) setState(() => _locked = false);
        return;
      }
      final ok = await _auth.authenticate(
        localizedReason: AppI18n.t(
          'Unlock Personaa to view your messages, calls, and devices',
          'افتح بيرسونا لعرض رسائلك ومكالماتك',
        ),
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
        _receiveShared();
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
    } finally {
      _authInProgress = false;
      _pausedAt = null;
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
        } else {
          _receiveShared();
        }
      }
    } catch (_) {
      // PC server unreachable: fall back to what this phone knows locally.
      AssistantProfile? local;
      try {
        local = await _api.local.fetchProfile();
      } catch (_) {}
      if (!mounted) return;
      final done = local?.setupCompleted ?? false;
      _appLockEnabled = local?.appLockEnabled ?? true;
      setState(() {
        _needsSetup = !done;
        _locked = done && _appLockEnabled;
        _ready = true;
      });
      if (done) {
        _sync.start();
        if (_locked) {
          _unlock();
        } else {
          _receiveShared();
        }
      }
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(api: _api, device: _device, sync: _sync),
      ),
    );
    try {
      final p = await _api.local.fetchProfile();
      _appLockEnabled = p.appLockEnabled;
    } catch (_) {}
    if (mounted) setState(() {});
  }

  void _goTo(int index) {
    if (mounted) setState(() => _index = index);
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
                const PersonaaLogo(size: 64),
                const SizedBox(height: 20),
                Text(
                  AppI18n.t(
                    'Personaa is locked.\nBackground call & message sync stays active.',
                    'تطبيق بيرسونا مقفل.\nالمزامنة في الخلفية ما زالت نشطة.',
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _unlock,
                  icon: const Icon(Icons.fingerprint),
                  label: Text(AppI18n.t('Unlock', 'فتح القفل')),
                ),
                if (_lockError != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _lockError!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    final Widget page;
    switch (_index) {
      case 1:
        page = InboxScreen(api: _api, device: _device, sync: _sync);
      case 2:
        page = AgentScreen(api: _api, device: _device);
      case 3:
        page = CalendarScreen(api: _api, device: _device, sync: _sync);
      case 4:
        page = GoalsScreen(api: _api, device: _device, sync: _sync);
      default:
        page = TodayScreen(
          api: _api,
          device: _device,
          sync: _sync,
          onOpenTab: _goTo,
          onOpenSettings: _openSettings,
        );
    }

    return Scaffold(
      appBar: AppBar(
        title: const PersonaaLogo(size: 30),
        actions: [
          ValueListenableBuilder<String>(
            valueListenable: _sync.statusText,
            builder: (_, status, _) => TextButton.icon(
              onPressed: _sync.syncNow,
              icon: const Icon(Icons.sync, size: 18),
              label: Text(
                status.isEmpty ? AppI18n.t('Sync', 'مزامنة') : status,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
          IconButton(
            tooltip: AppI18n.t('Quick voice command', 'أمر صوتي سريع'),
            onPressed: () => VoiceAssistant.runQuickVoiceCommand(
              context,
              api: _api,
              device: _device,
            ),
            icon: const Icon(Icons.mic_none),
          ),
          IconButton(
            tooltip: AppI18n.t('Settings', 'الإعدادات'),
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: SafeArea(top: false, child: page),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _goTo,
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.wb_sunny_outlined),
            selectedIcon: const Icon(Icons.wb_sunny),
            label: AppI18n.t('Today', 'اليوم'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.inbox_outlined),
            selectedIcon: const Icon(Icons.inbox),
            label: AppI18n.t('Inbox', 'الوارد'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.auto_awesome_outlined),
            selectedIcon: const Icon(Icons.auto_awesome),
            label: AppI18n.t('Assistant', 'المساعد'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.calendar_month_outlined),
            selectedIcon: const Icon(Icons.calendar_month),
            label: AppI18n.t('Calendar', 'التقويم'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.flag_outlined),
            selectedIcon: const Icon(Icons.flag),
            label: AppI18n.t('Goals', 'الأهداف'),
          ),
        ],
      ),
    );
  }
}
