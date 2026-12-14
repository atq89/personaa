import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/agent_prompts.dart';
import '../services/api_client.dart';
import '../services/app_i18n.dart';
import 'ui_kit.dart';

/// "Open <file>" button for a Word / PowerPoint / Excel file the PC built or updated.
/// It asks the PC for a short-lived link and opens it, so the phone downloads the file.
class FileChip extends StatelessWidget {
  final AgentFile? file;
  final ApiClient api;
  const FileChip(this.file, {required this.api, super.key});

  static IconData _icon(String kind) => switch (kind) {
        'pptx' => Icons.slideshow_outlined,
        'xlsx' => Icons.table_chart_outlined,
        _ => Icons.description_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final f = file;
    if (f == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: FilledButton.icon(
        icon: Icon(_icon(f.kind), size: 18),
        label: Text(
          AppI18n.t('Open ${f.name}', 'افتح ${f.name}'),
          overflow: TextOverflow.ellipsis,
        ),
        onPressed: () async {
          try {
            final uri = await api.documentLink(f.id);
            final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
            if (!ok && context.mounted) {
              Ui.toast(context, AppI18n.t('Could not open the download link.', 'تعذر فتح رابط التنزيل.'));
            }
          } catch (e) {
            if (context.mounted) Ui.toast(context, Ui.err(e));
          }
        },
      ),
    );
  }
}
