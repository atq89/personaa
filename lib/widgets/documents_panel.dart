import 'package:material_ui/material_ui.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';

/// Settings panel: where the PC keeps Word / PowerPoint / Excel files and the optional copy to Google Drive.
class DocumentsPanel extends StatefulWidget {
  const DocumentsPanel({super.key, required this.api});
  final ApiClient api;

  @override
  State<DocumentsPanel> createState() => _DocumentsPanelState();
}

class _DocumentsPanelState extends State<DocumentsPanel> {
  final _dirCtrl = TextEditingController();
  final _folderCtrl = TextEditingController();
  Map<String, dynamic> _info = const {};
  bool _driveOn = false;
  bool _busy = false;
  String _msg = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _dirCtrl.dispose();
    _folderCtrl.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _drive => Map<String, dynamic>.from((_info['drive'] as Map?) ?? const {});

  Future<void> _load() async {
    if (widget.api.isStandalone) return;
    try {
      final j = await widget.api.documentSettings();
      if (!mounted) return;
      setState(() {
        _info = j;
        _dirCtrl.text = (j['docs_dir'] ?? '').toString();
        _folderCtrl.text = (j['drive_folder'] ?? 'Personaa').toString();
        _driveOn = j['drive_enabled'] == true;
        _msg = '';
      });
    } catch (e) {
      if (mounted) setState(() => _msg = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() call, {String? done}) async {
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      final j = await call();
      if (!mounted) return;
      setState(() {
        _info = j;
        _driveOn = j['drive_enabled'] == true;
        _msg = done ?? '';
      });
    } catch (e) {
      if (mounted) setState(() => _msg = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.api.isStandalone) {
      return Text(AppI18n.t('Documents are built by your PC server (Settings > Connections).', 'المستندات تُبنى على خادم الكمبيوتر (الإعدادات > الاتصال).'));
    }
    final d = _drive;
    final connected = d['connected'] == true;
    final connecting = d['connecting'] == true;
    final hasSecret = d['client_secret'] == true;
    final err = (d['error'] ?? '').toString();
    final status = connected
        ? AppI18n.t('Connected to Google Drive', 'متصل بـ Google Drive')
        : connecting
            ? AppI18n.t('Waiting for you to approve on the PC…', 'بانتظار الموافقة على الكمبيوتر…')
            : hasSecret
                ? AppI18n.t('Not connected yet', 'غير متصل بعد')
                : AppI18n.t('Needs the Google client file on the PC (steps below)', 'يحتاج ملف عميل Google على الكمبيوتر (الخطوات أدناه)');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppI18n.t('Files are saved on the PC in:', 'تُحفظ الملفات على الكمبيوتر في:') + '\n${_info['docs_dir_effective'] ?? ''}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _dirCtrl,
          decoration: InputDecoration(
            labelText: AppI18n.t('Use another folder on the PC (optional)', 'استخدم مجلداً آخر على الكمبيوتر (اختياري)'),
            hintText: r'D:\Documents\Personaa',
            helperText: AppI18n.t('Leave empty for the default. Existing files are not moved.', 'اتركه فارغاً للافتراضي. لا تُنقل الملفات الموجودة.'),
            helperMaxLines: 2,
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: _busy ? null : () => _run(() => widget.api.saveDocumentSettings({'docs_dir': _dirCtrl.text.trim()}), done: AppI18n.t('Folder saved.', 'تم حفظ المجلد.')),
            child: Text(AppI18n.t('Save folder', 'حفظ المجلد')),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(AppI18n.t('Add pictures from the web when asked', 'أضف صوراً من الإنترنت عند الطلب')),
          subtitle: Text(AppI18n.t('Free-licence photos (Openverse / Wikimedia), searched with private names removed. Say "add pictures" or "with charts".',
              'صور مرخّصة مجاناً (Openverse / Wikimedia) تُبحث بعد إخفاء الأسماء الخاصة. قل «أضف صور» أو «مع رسوم بيانية».')),
          value: _info['web_images'] != false,
          onChanged: _busy ? null : (v) => _run(() => widget.api.saveDocumentSettings({'web_images': v})),
        ),
        const Divider(),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(AppI18n.t('Also save new files to Google Drive', 'احفظ الملفات الجديدة في Google Drive أيضاً')),
          subtitle: Text(status),
          value: _driveOn,
          onChanged: _busy ? null : (v) => _run(() => widget.api.saveDocumentSettings({'drive_enabled': v})),
        ),
        TextField(
          controller: _folderCtrl,
          decoration: InputDecoration(
            labelText: AppI18n.t('Google Drive folder name', 'اسم مجلد Google Drive'),
            helperText: AppI18n.t('Created in your Drive if it does not exist. The cloud-AI prompts will ask Claude / Gemini / ChatGPT to save there too.',
                'يُنشأ في Drive إن لم يكن موجوداً. وستطلب أوامر الذكاء السحابي حفظ الملف فيه أيضاً.'),
            helperMaxLines: 3,
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: _busy ? null : () => _run(() => widget.api.saveDocumentSettings({'drive_folder': _folderCtrl.text.trim()}), done: AppI18n.t('Folder name saved.', 'تم حفظ الاسم.')),
              child: Text(AppI18n.t('Save name', 'حفظ الاسم')),
            ),
            if (!connected)
              FilledButton.tonal(
                onPressed: _busy ? null : () => _run(widget.api.driveConnect, done: AppI18n.t('A Google sign-in page opened on the PC. Approve it there, then tap Refresh.', 'فُتحت صفحة تسجيل دخول Google على الكمبيوتر. وافق هناك ثم اضغط تحديث.')),
                child: Text(AppI18n.t('Connect Google Drive', 'ربط Google Drive')),
              ),
            if (connected)
              TextButton(
                onPressed: _busy ? null : () => _run(widget.api.driveDisconnect, done: AppI18n.t('Disconnected.', 'تم قطع الاتصال.')),
                child: Text(AppI18n.t('Disconnect', 'قطع الاتصال')),
              ),
            TextButton(onPressed: _busy ? null : _load, child: Text(AppI18n.t('Refresh', 'تحديث'))),
          ],
        ),
        if (err.isNotEmpty) Text(err, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (_msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_msg)),
        if (!connected)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(AppI18n.t('One-time Google setup (about 5 minutes)', 'إعداد Google لمرة واحدة (نحو 5 دقائق)')),
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(AppI18n.t(
                  '1. On the PC open console.cloud.google.com and create a project.\n'
                      '2. APIs & Services > Library > enable "Google Drive API".\n'
                      '3. OAuth consent screen: User type External, add yourself as a test user.\n'
                      '4. Credentials > Create credentials > OAuth client ID > "Desktop app".\n'
                      '5. Download the JSON and save it as:\n${d['secret_path'] ?? r'backend\data\google_client_secret.json'}\n'
                      '6. Restart start_pc_server.bat once, then tap Connect Google Drive here.\n'
                      'Personaa only sees files it creates itself, never the rest of your Drive.',
                  '١. على الكمبيوتر افتح console.cloud.google.com وأنشئ مشروعاً.\n'
                      '٢. APIs & Services > Library ثم فعّل "Google Drive API".\n'
                      '٣. شاشة الموافقة: النوع External وأضف نفسك كمستخدم تجريبي.\n'
                      '٤. Credentials > Create credentials > OAuth client ID > "Desktop app".\n'
                      '٥. نزّل ملف JSON واحفظه باسم:\n${d['secret_path'] ?? r'backend\data\google_client_secret.json'}\n'
                      '٦. أعد تشغيل start_pc_server.bat مرة واحدة ثم اضغط ربط Google Drive هنا.\n'
                      'يرى Personaa الملفات التي ينشئها بنفسه فقط، لا بقية Drive.',
                )),
              ),
            ],
          ),
      ],
    );
  }
}
