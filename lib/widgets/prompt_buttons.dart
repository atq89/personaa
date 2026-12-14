import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/agent_prompts.dart';
import '../services/app_i18n.dart';
import 'ui_kit.dart';

/// "Copy prompt for Claude / Gemini / ChatGPT" buttons (plus a shortcut that opens the app).
class PromptButtons extends StatelessWidget {
  final List<AgentPrompt> prompts;
  const PromptButtons(this.prompts, {super.key});

  static const _urls = {
    'claude': 'https://claude.ai/new',
    'gemini': 'https://gemini.google.com/app',
    'chatgpt': 'https://chatgpt.com',
  };

  @override
  Widget build(BuildContext context) {
    if (prompts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final p in prompts) ...[
            FilledButton.tonalIcon(
              icon: const Icon(Icons.copy_all_outlined, size: 18),
              label: Text(AppI18n.t('Copy prompt for ${p.target}', 'انسخ البرومبت لـ ${p.target}')),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: p.text));
                if (context.mounted) {
                  Ui.toast(context, AppI18n.t('Copied. Paste it in ${p.target}.', 'تم النسخ. الصقه في ${p.target}.'));
                }
              },
            ),
            IconButton(
              tooltip: AppI18n.t('Open ${p.target}', 'افتح ${p.target}'),
              icon: const Icon(Icons.open_in_new, size: 18),
              onPressed: () async {
                final url = _urls[p.target.toLowerCase()];
                if (url != null) await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
              },
            ),
          ],
        ],
      ),
    );
  }
}
