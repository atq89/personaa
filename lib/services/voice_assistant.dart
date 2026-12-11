import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/assistant_models.dart';
import 'api_client.dart';
import 'device_bridge.dart';
import 'voice_service.dart';

/// Shared voice command handler & interactive critical-message assistant.
class VoiceAssistant {
  static const String _prefPassphrase = 'voice_passphrase';
  static bool _interactiveOpen = false;

  static Future<String> getPassphrase() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_prefPassphrase) ?? '').trim();
  }

  static Future<void> setPassphrase(String phrase) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefPassphrase, phrase.trim());
  }

  static bool _isYes(String text) {
    final lower = text.toLowerCase();
    return const [
      'yes',
      'yeah',
      'yep',
      'sure',
      'ok',
      'okay',
      'go ahead',
      'summarize',
      'summary',
      'send',
      'do it',
      'proceed',
      'confirm',
      'نعم',
      'ايوه',
      'أيوة',
      'تمام',
      'موافق',
      'لخص',
      'تفضل',
      'أرسل',
      'ارسل',
      'نفذ',
    ].any((w) => lower.contains(w));
  }

  static bool _isNo(String text) {
    final lower = text.toLowerCase();
    return const [
      'no',
      'nope',
      'cancel',
      'stop',
      'skip',
      'dont',
      "don't",
      'not now',
      'لا',
      'إلغاء',
      'الغاء',
      'تخطي',
      'توقف',
    ].any((w) => lower.contains(w));
  }

  static Future<({bool ok, String cleaned})> _verifyPassphrase(
    String spoken,
  ) async {
    final phrase = await getPassphrase();
    if (phrase.isEmpty) return (ok: true, cleaned: spoken);
    final rx = RegExp(RegExp.escape(phrase), caseSensitive: false);
    if (!rx.hasMatch(spoken)) {
      return (ok: false, cleaned: spoken);
    }
    return (
      ok: true,
      cleaned: spoken.replaceAll(rx, '').replaceAll(RegExp(r'\s+'), ' ').trim(),
    );
  }

  /// Tries direct voice/text device actions (critical summary, open app, send message).
  /// Returns null when the query should be answered by the LLM (`askAgent`).
  static Future<String?> tryHandleCommand(
    BuildContext context, {
    required String command,
    required ApiClient api,
    required DeviceBridge? device,
    bool requirePassphraseForMutations = false,
  }) async {
    var trimmed = command.trim();
    if (trimmed.isEmpty) return null;

    if (requirePassphraseForMutations) {
      final check = await _verifyPassphrase(trimmed);
      if (!check.ok) {
        return 'Voice security check failed: say your voice passphrase first.';
      }
      trimmed = check.cleaned;
    }

    final lower = trimmed.toLowerCase();

    // 1. Trigger interactive critical message flow on voice request
    if ((lower.contains('critical') || lower.contains('حرج') || lower.contains('طارئ')) &&
        (lower.contains('summarize') ||
            lower.contains('summary') ||
            lower.contains('check') ||
            lower.contains('action') ||
            lower.contains('go ahead') ||
            lower.contains('لخص') ||
            lower.contains('اقرأ'))) {
      final msgs = await api.fetchMessages();
      final critical = msgs
          .where((m) => m.priority == 'critical' && m.status == 'unread')
          .toList();
      if (critical.isEmpty) {
        return 'You have no unread critical messages right now.';
      }
      if (context.mounted && device != null) {
        await runInteractiveCriticalFlow(
          context,
          api: api,
          device: device,
          msg: critical.first,
          totalCount: critical.length,
          skipFirstPrompt: true,
        );
        return 'Handled critical message from ${critical.first.senderName}.';
      }
    }

    // 2. Open installed app
    final openMatch = RegExp(
      r'^(?:open|launch|start|افتح)\s+(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (openMatch != null && device != null) {
      final target = openMatch.group(1)!.trim();
      final ok = await device.openInstalledApp(target);
      return ok
          ? 'Opening $target...'
          : 'Could not find an installed app matching "$target".';
    }

    // 3. Send WhatsApp / Email / SMS to a contact
    final sendMatch = RegExp(
      r'^(?:send|write|message|أرسل|راسل)\s+(?:a\s+)?(whatsapp|email|sms|text)\s+(?:to|إلى)\s+(.+?)\s+(?:saying|with|that|:|\-)\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (sendMatch != null && device != null) {
      final rawChan = sendMatch.group(1)!.toLowerCase();
      final channel = rawChan == 'text' ? 'sms' : rawChan;
      final recipient = sendMatch.group(2)!.trim();
      final msgBody = sendMatch.group(3)!.trim();
      final err = await device.launchEmailOrSms(
        channel: channel,
        address: recipient,
        senderName: recipient,
        subject: 'Message',
        body: msgBody,
      );
      return err ?? 'Opened $channel to send your message to $recipient.';
    }

    return null;
  }

  /// Global 1-tap voice command button usable from any screen.
  static Future<void> runQuickVoiceCommand(
    BuildContext context, {
    required ApiClient api,
    required DeviceBridge device,
  }) async {
    final spoken = await device.listenVoiceCommand(
      prompt: 'Speak command (summary, open app, send message, weather...)',
    );
    if (spoken.isEmpty || !context.mounted) return;

    final handled = await tryHandleCommand(
      context,
      command: spoken,
      api: api,
      device: device,
      requirePassphraseForMutations: true,
    );
    String reply;
    if (handled != null) {
      reply = handled;
    } else {
      final coords = await device.getCurrentCoordinates();
      reply = await api.askAgent(
        spoken,
        lat: coords?.lat,
        lon: coords?.lon,
        device: device,
      );
    }

    await VoiceService.speak(reply, vault: api.local.vault, force: true);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Voice: "$spoken"'),
        content: SingleChildScrollView(child: Text(reply)),
        actions: [
          TextButton(
            onPressed: () {
              VoiceService.stop();
              Navigator.pop(ctx);
            },
            child: const Text('Close'),
          ),
          FilledButton.icon(
            onPressed: () {
              VoiceService.stop();
              Navigator.pop(ctx);
              runQuickVoiceCommand(context, api: api, device: device);
            },
            icon: const Icon(Icons.mic),
            label: const Text('Ask Again'),
          ),
        ],
      ),
    );
  }

  /// Hands-free 2-step flow when a critical message arrives:
  /// 1) Announces count & asks whether to summarize and take action.
  /// 2) Reads summary, analysis, and proposed reply aloud, then asks to go ahead.
  /// 3) Executes send on confirmation.
  static Future<void> runInteractiveCriticalFlow(
    BuildContext context, {
    required ApiClient api,
    required DeviceBridge device,
    required AssistantMessage msg,
    required int totalCount,
    bool skipFirstPrompt = false,
  }) async {
    if (_interactiveOpen || !context.mounted) return;
    _interactiveOpen = true;
    try {
      String stage = skipFirstPrompt ? 'confirm_action' : 'ask_summarize';
      String summaryText =
          'From ${msg.senderName}${msg.subject.isNotEmpty ? ' regarding ${msg.subject}' : ''}. '
          'Summary: ${msg.needsSummary}. '
          'Analysis: ${msg.analysis}. '
          'Suggested ${msg.channel} reply: "${msg.suggestedReply}". '
          'Should I go ahead and send it?';

      if (!skipFirstPrompt) {
        await VoiceService.speak(
          'You have $totalCount critical message${totalCount > 1 ? 's' : ''}. '
          'Latest from ${msg.senderName}. '
          'Tell me if you want me to summarize it for you and take action.',
          vault: api.local.vault,
          force: true,
        );
      } else {
        await VoiceService.speak(summaryText, vault: api.local.vault, force: true);
      }

      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            Future<void> approveAndSend() async {
              await api.sendReply(msg.id, msg.suggestedReply);
              final err = await device.launchEmailOrSms(
                channel: msg.channel,
                address: msg.senderAddress,
                senderName: msg.senderName,
                subject: msg.subject.isEmpty ? 'Re: Message' : 'Re: ${msg.subject}',
                body: msg.suggestedReply,
              );
              final msgDone = err ?? 'Going ahead and opening ${msg.channel} to ${msg.senderName}.';
              await VoiceService.speak(msgDone, vault: api.local.vault, force: true);
              if (ctx.mounted) Navigator.pop(ctx);
            }

            Future<void> summarizeNow() async {
              stage = 'confirm_action';
              setLocal(() {});
              await VoiceService.speak(summaryText, vault: api.local.vault, force: true);
            }

            Future<void> listenReply() async {
              final spoken = await device.listenVoiceCommand(
                prompt: stage == 'ask_summarize'
                    ? 'Say "Yes, summarize" or "Cancel"...'
                    : 'Say "Go ahead" to send, or "No" to cancel...',
              );
              if (spoken.isEmpty) return;
              if (_isNo(spoken)) {
                await VoiceService.speak('Okay, cancelled.', vault: api.local.vault, force: true);
                if (ctx.mounted) Navigator.pop(ctx);
                return;
              }
              if (stage == 'ask_summarize') {
                if (_isYes(spoken)) {
                  await summarizeNow();
                }
              } else {
                if (_isYes(spoken)) {
                  final check = await _verifyPassphrase(spoken);
                  if (!check.ok) {
                    await VoiceService.speak(
                      'Please include your voice passphrase to confirm sending.',
                      vault: api.local.vault,
                      force: true,
                    );
                    return;
                  }
                  await approveAndSend();
                }
              }
            }

            return AlertDialog(
              title: Text(
                stage == 'ask_summarize'
                    ? 'Critical Message Alert ($totalCount)'
                    : 'Confirm Action — ${msg.senderName}',
              ),
              content: SingleChildScrollView(
                child: Text(
                  stage == 'ask_summarize'
                      ? 'You have $totalCount critical message(s).\n'
                          'Latest from ${msg.senderName}.\n\n'
                          'Want me to summarize it and suggest an action?'
                      : summaryText,
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    VoiceService.stop();
                    Navigator.pop(ctx);
                  },
                  child: const Text('Not Now'),
                ),
                OutlinedButton.icon(
                  onPressed: listenReply,
                  icon: const Icon(Icons.mic),
                  label: const Text('Reply by Voice'),
                ),
                if (stage == 'ask_summarize')
                  FilledButton(
                    onPressed: summarizeNow,
                    child: const Text('Summarize'),
                  )
                else
                  FilledButton(
                    onPressed: approveAndSend,
                    child: const Text('Go Ahead & Send'),
                  ),
              ],
            );
          },
        ),
      );
    } finally {
      _interactiveOpen = false;
    }
  }
}
