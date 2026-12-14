import 'package:material_ui/material_ui.dart';
import '../models/call_archive_models.dart';
import '../screens/call_archive_screen.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import '../services/call_recording_sync.dart';
import 'ui_kit.dart';

/// Settings panel for call transcripts: what is recorded, where it comes from, how long it is kept.
class CallTranscriptsPanel extends StatefulWidget {
  const CallTranscriptsPanel({super.key, required this.api});
  final ApiClient api;

  @override
  State<CallTranscriptsPanel> createState() => _CallTranscriptsPanelState();
}

class _CallTranscriptsPanelState extends State<CallTranscriptsPanel> {
  CallArchiveSettings? _s;
  Map<String, dynamic> _info = const {};
  Map<String, dynamic> _vinfo = const {};
  String _error = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.api.isStandalone) return;
    try {
      final s = await widget.api.fetchCallSettings();
      final info = await CallRecordingSync.info();
      final vinfo = await CallRecordingSync.voiceInfo();
      if (!mounted) return;
      setState(() {
        _s = s;
        _info = info;
        _vinfo = vinfo;
        _error = '';
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _save(Map<String, dynamic> patch) async {
    setState(() => _busy = true);
    try {
      final s = await widget.api.saveCallSettings(patch);
      if (mounted) setState(() => _s = s);
      if (patch['enabled'] == true) CallRecordingSync.run(widget.api, force: true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _switch(String title, String subtitle, bool value, String key, {bool enabled = true}) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(title),
      subtitle: subtitle.isEmpty ? null : Text(subtitle, style: const TextStyle(fontSize: 12)),
      value: value,
      onChanged: (_busy || !enabled) ? null : (v) => _save({key: v}),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.api.isStandalone) {
      return Text(AppI18n.t(
        'Call transcripts use the speech engine on your PC. Connect the PC server first (Settings > Connections).',
        'نسخ المكالمات يستخدم محرك الكلام في الكمبيوتر. اربط خادم الكمبيوتر أولاً (الإعدادات > الاتصال).',
      ));
    }
    final s = _s;
    if (s == null) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: _error.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_error, style: const TextStyle(color: Color(0xFFEF6C00))),
                TextButton(onPressed: _load, child: Text(AppI18n.t('Retry', 'إعادة المحاولة'))),
              ]),
      );
    }
    final access = _info['access'] == true;
    final samsung = (_info['manufacturer'] ?? '').toString().toLowerCase().contains('samsung');
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _switch(
          AppI18n.t('Transcribe and archive calls', 'نسخ المكالمات وأرشفتها'),
          AppI18n.t('Off until you turn it on. Text, summary and suggestions stay on your PC.', 'متوقف حتى تشغله. النص والملخص والاقتراحات تبقى على كمبيوترك.'),
          s.enabled,
          'enabled',
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            s.engineInstalled
                ? AppI18n.t(
                    'Speech engine ready: ${s.engineModel} on ${s.engineDevice}. Noise filter ${s.denoise ? 'on' : 'off (install ffmpeg on the PC to turn it on)'}.',
                    'محرك الكلام جاهز: ${s.engineModel} على ${s.engineDevice}. تصفية الضجيج ${s.denoise ? 'تعمل' : 'متوقفة (ثبّت ffmpeg على الكمبيوتر لتشغيلها)'}.',
                  )
                : AppI18n.t(
                    'The speech engine is not installed on the PC yet: close start_pc_server.bat and start it again (it installs it; the first call downloads the model).',
                    'محرك الكلام غير مثبت على الكمبيوتر بعد: أغلق start_pc_server.bat وشغّله من جديد (سيثبته، وأول مكالمة تنزّل النموذج).',
                  ),
            style: TextStyle(fontSize: 12, color: s.engineInstalled ? cs.onSurfaceVariant : const Color(0xFFEF6C00)),
          ),
        ),
        if (s.enabled) ...[
          _switch(AppI18n.t('Calls Personaa answers (Twilio)', 'المكالمات التي يرد عليها بيرسونا (Twilio)'), '', s.twilio, 'twilio'),
          _switch(
            AppI18n.t("My phone's own call recordings", 'تسجيلات المكالمات من هاتفي'),
            AppI18n.t('Picks up new recordings made by the phone (Samsung, Xiaomi, Huawei, Oppo).', 'يلتقط التسجيلات الجديدة التي يصنعها الهاتف (سامسونج، شاومي، هواوي، أوبو).'),
            s.phoneRecordings,
            'phone_recordings',
          ),
          _switch(
            AppI18n.t('Recordings I make with the microphone', 'تسجيلات أصنعها بالميكروفون'),
            AppI18n.t('For speaker-phone calls and meetings: Record button in the Call archive.', 'للمكالمات على مكبر الصوت والاجتماعات: زر التسجيل في أرشيف المكالمات.'),
            s.mic,
            'mic',
          ),
          _switch(
            AppI18n.t('WhatsApp voice messages', 'الرسائل الصوتية في واتساب'),
            AppI18n.t(
              'Turns each new voice message into text on your PC and puts what it asks for in your Inbox (who must act, appointment, call back).',
              'يحوّل كل رسالة صوتية جديدة إلى نص على كمبيوترك ويضع ما تطلبه في الوارد (من عليه التصرف، موعد، اتصال).',
            ),
            s.voiceNotes,
            'voice_notes',
          ),
          if (CallRecordingSync.available && s.voiceNotes)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppI18n.t(
                      'Personaa reads the voice files WhatsApp saves on this phone (WhatsApp must download them: auto-download on). '
                          'If nothing arrives, choose the folder once: Android > media > com.whatsapp > WhatsApp > Media > WhatsApp Voice Notes, then "Use this folder".',
                      'يقرأ بيرسونا ملفات الصوت التي يحفظها واتساب على هذا الهاتف (يجب أن ينزّلها واتساب: التنزيل التلقائي). '
                          'إذا لم يصل شيء فاختر المجلد مرة واحدة: Android > media > com.whatsapp > WhatsApp > Media > WhatsApp Voice Notes ثم "استخدام هذا المجلد".',
                    ),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      if (_vinfo['access'] != true)
                        FilledButton.icon(
                          onPressed: () async {
                            await CallRecordingSync.requestAccess();
                            await _load();
                          },
                          icon: const Icon(Icons.audio_file_outlined, size: 18),
                          label: Text(AppI18n.t('Allow access to audio', 'السماح بالوصول للصوتيات')),
                        ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await CallRecordingSync.pickVoiceFolder();
                          await _load();
                        },
                        icon: const Icon(Icons.folder_open_outlined, size: 18),
                        label: Text(_vinfo['folder'] == true
                            ? AppI18n.t('Change voice-notes folder', 'تغيير مجلد الرسائل الصوتية')
                            : AppI18n.t('Choose voice-notes folder', 'اختيار مجلد الرسائل الصوتية')),
                      ),
                      if (_vinfo['access'] == true || _vinfo['folder'] == true)
                        Pill(AppI18n.t('Ready', 'جاهز'), color: const Color(0xFF2E7D32), icon: Icons.check),
                    ],
                  ),
                  if ((_vinfo['status'] ?? '').toString().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '${AppI18n.t('Last voice message', 'آخر رسالة صوتية')}: ${_vinfo['status']}',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
          _switch(
            AppI18n.t('Upload only on Wi-Fi', 'الرفع عبر الواي فاي فقط'),
            AppI18n.t('Saves mobile data: recordings wait until Wi-Fi.', 'يوفر بيانات الجوال: التسجيلات تنتظر الواي فاي.'),
            s.wifiOnly,
            'wifi_only',
          ),
          _switch(
            AppI18n.t('Suggest calendar, reminders and goals', 'اقتراح مواعيد وتذكيرات وأهداف'),
            AppI18n.t('After each call, with an Add button (nothing is added without you).', 'بعد كل مكالمة مع زر إضافة (لا يُضاف شيء دون موافقتك).'),
            s.suggest,
            'suggest',
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: DropdownButtonFormField<int>(
              key: ValueKey('ret-${s.retentionDays}'),
              initialValue: const [0, 30, 90, 365].contains(s.retentionDays) ? s.retentionDays : 0,
              isExpanded: true,
              decoration: InputDecoration(labelText: AppI18n.t('Keep transcripts', 'مدة حفظ النصوص')),
              items: [
                DropdownMenuItem(value: 0, child: Text(AppI18n.t('Forever', 'للأبد'))),
                DropdownMenuItem(value: 30, child: Text(AppI18n.t('30 days', '30 يوماً'))),
                DropdownMenuItem(value: 90, child: Text(AppI18n.t('90 days', '90 يوماً'))),
                DropdownMenuItem(value: 365, child: Text(AppI18n.t('1 year', 'سنة'))),
              ],
              onChanged: _busy ? null : (v) => _save({'retention_days': v ?? 0}),
            ),
          ),
          if (CallRecordingSync.available && s.phoneRecordings) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    samsung
                        ? AppI18n.t('Samsung call recording', 'تسجيل المكالمات في سامسونج')
                        : AppI18n.t("Your phone's call recorder", 'مسجّل المكالمات في هاتفك'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    AppI18n.t(
                      'Android does not let any app switch call recording on for you, so do this once in the Phone app: ${samsung ? 'Phone > ⋮ > Settings > Record calls > Auto record calls > All calls.' : 'open Phone > Settings and turn on automatic call recording (Samsung, Xiaomi, Huawei and Oppo have it; Google Phone saves recordings where apps cannot read them).'} Some countries or carriers hide this option.',
                      'أندرويد لا يسمح لأي تطبيق بتشغيل تسجيل المكالمات عنك، فافعل ذلك مرة واحدة من تطبيق الهاتف: ${samsung ? 'الهاتف > ⋮ > الإعدادات > تسجيل المكالمات > تسجيل المكالمات تلقائياً > كل المكالمات.' : 'افتح الهاتف > الإعدادات وشغّل التسجيل التلقائي (يتوفر في سامسونج وشاومي وهواوي وأوبو؛ تطبيق جوجل يحفظ التسجيلات حيث لا تقرؤها التطبيقات).'} بعض الدول أو شركات الاتصال تخفي هذا الخيار.',
                    ),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      OutlinedButton.icon(
                        onPressed: CallRecordingSync.openPhoneApp,
                        icon: const Icon(Icons.phone_outlined, size: 18),
                        label: Text(AppI18n.t('Open Phone app', 'فتح تطبيق الهاتف')),
                      ),
                      if (!access)
                        FilledButton.icon(
                          onPressed: () async {
                            await CallRecordingSync.requestAccess();
                            await _load();
                          },
                          icon: const Icon(Icons.audio_file_outlined, size: 18),
                          label: Text(AppI18n.t('Allow access to recordings', 'السماح بالوصول للتسجيلات')),
                        )
                      else
                        Pill(AppI18n.t('Access allowed', 'الوصول مسموح'), color: const Color(0xFF2E7D32), icon: Icons.check),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            AppI18n.t(
              'Please tell the other person when a call is recorded: recording rules differ by country.',
              'من فضلك أخبر الطرف الآخر عند تسجيل المكالمة: أنظمة التسجيل تختلف من بلد لآخر.',
            ),
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ],
        if (_error.isNotEmpty) Text(_error, style: const TextStyle(color: Color(0xFFEF6C00), fontSize: 12)),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CallArchiveScreen(api: widget.api))),
          icon: const Icon(Icons.library_books_outlined),
          label: Text(AppI18n.t('Open call archive', 'فتح أرشيف المكالمات')),
        ),
      ],
    );
  }
}
