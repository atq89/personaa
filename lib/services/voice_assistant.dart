import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/assistant_models.dart';
import 'api_client.dart';
import 'app_i18n.dart';
import 'device_bridge.dart';
import 'local_engine.dart';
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

  /// Whole-word/phrase match (Unicode aware) so "no" does not match "know",
  /// "ok" does not match "book", and "لا" does not match "السلام".
  static bool _hasPhrase(String text, List<String> phrases) {
    final lower = text.toLowerCase();
    for (final p in phrases) {
      final rx = RegExp(
        '(?<![\\p{L}\\p{N}])${RegExp.escape(p)}(?![\\p{L}\\p{N}])',
        unicode: true,
      );
      if (rx.hasMatch(lower)) return true;
    }
    return false;
  }

  static bool isYes(String text) => _isYes(text);
  static bool isNo(String text) => _isNo(text);

  static bool _isYes(String text) {
    if (_isNo(text) && !_hasPhrase(text, const ['go ahead', 'send it'])) return false;
    return _hasPhrase(text, const [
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
      'اكيد',
      'أكيد',
      'طيب',
    ]);
  }

  static bool _isNo(String text) {
    return _hasPhrase(text, const [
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
      'لاحقاً',
      'لاحقا',
      'مو الحين',
    ]);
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
        return AppI18n.t(
          'Voice security check failed: say your voice passphrase first.',
          'فشل التحقق الصوتي: قل كلمة الأمان أولاً.',
        );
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
        return AppI18n.t(
          'You have no unread critical messages right now.',
          'لا توجد رسائل حرجة غير مقروءة حالياً.',
        );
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
        return AppI18n.t(
          'Handled critical message from ${critical.first.senderName}.',
          'تمت معالجة الرسالة الحرجة من ${critical.first.senderName}.',
        );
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
          ? AppI18n.t('Opening $target…', 'جارٍ فتح $target…')
          : AppI18n.t(
              'Could not find an installed app matching "$target".',
              'لم أجد تطبيقاً مثبتاً باسم "$target".',
            );
    }

    // 3. Send WhatsApp / Email / SMS to a contact (English & Arabic)
    final sendMatch = RegExp(
      r'^(?:send|write|message|أرسل|ارسل|راسل)\s+(?:a\s+)?(whatsapp|email|sms|text|واتساب|واتس|إيميل|ايميل|بريد|رسالة)\s+(?:to|إلى|الى|ل)\s+(.+?)\s+(?:saying|with|that|بأن|بان|نصها|تقول|:|\-)\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (sendMatch != null && device != null) {
      final rawChan = sendMatch.group(1)!.toLowerCase();
      final channel = (rawChan == 'text' || rawChan == 'رسالة')
          ? 'sms'
          : (rawChan == 'واتساب' || rawChan == 'واتس')
              ? 'whatsapp'
              : (rawChan == 'إيميل' || rawChan == 'ايميل' || rawChan == 'بريد')
                  ? 'email'
                  : rawChan;
      final recipient = sendMatch.group(2)!.trim();
      final msgBody = sendMatch.group(3)!.trim();
      if (context.mounted) {
        final err = await launchWithNumberFallback(
          context,
          device: device,
          channel: channel,
          address: recipient,
          senderName: recipient,
          subject: 'Message',
          body: msgBody,
        );
        return err ??
            AppI18n.t(
              'Opened $channel to send your message to $recipient.',
              'تم فتح $channel لإرسال رسالتك إلى $recipient.',
            );
      }
      return AppI18n.t('Could not open $channel.', 'تعذر فتح $channel.');
    }

    return null;
  }

  /// Launches WhatsApp/Email/SMS and prompts once for a missing phone number
  /// on unsaved senders (remembering it locally for future messages).
  static Future<String?> launchWithNumberFallback(
    BuildContext context, {
    required DeviceBridge device,
    required String channel,
    required String address,
    required String senderName,
    required String subject,
    required String body,
  }) async {
    final err = await device.launchEmailOrSms(
      channel: channel,
      address: address,
      senderName: senderName,
      subject: subject,
      body: body,
    );
    if (err == null || !device.lastMissingNumber || !context.mounted) {
      return err;
    }

    final numCtrl = TextEditingController();
    final who = senderName.isEmpty ? address : senderName;
    final entered = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppI18n.t('Number for $who', 'رقم $who')),
        content: TextField(
          controller: numCtrl,
          keyboardType: TextInputType.phone,
          autofocus: true,
          decoration: InputDecoration(
            labelText: AppI18n.t('Phone / WhatsApp number', 'رقم الجوال / واتساب'),
            hintText: '0501234567 / +966501234567',
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppI18n.t('Cancel', 'إلغاء')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, numCtrl.text.trim()),
            child: Text(AppI18n.t('Save & open', 'حفظ وفتح')),
          ),
        ],
      ),
    );
    Future.delayed(const Duration(milliseconds: 400), numCtrl.dispose);
    if (entered == null || entered.isEmpty) {
      return AppI18n.t('Cancelled — no phone number entered.', 'تم الإلغاء — لم يتم إدخال رقم.');
    }
    await device.rememberPhoneNumber(
      senderName.isEmpty ? address : senderName,
      entered,
    );
    return device.launchEmailOrSms(
      channel: channel,
      address: entered,
      senderName: senderName,
      subject: subject,
      body: body,
    );
  }

  /// Global 1-tap voice command button usable from any screen.
  static Future<void> runQuickVoiceCommand(
    BuildContext context, {
    required ApiClient api,
    required DeviceBridge device,
  }) async {
    final spoken = await device.listenVoiceCommand(
      prompt: AppI18n.t(
        'Speak a command (goal, summary, open app, send message, weather…)',
        'قل أمرك (هدف، ملخص، فتح تطبيق، إرسال رسالة، الطقس…)',
      ),
    );
    if (spoken.isEmpty || !context.mounted) return;

    if (GoalDraftSession.isGoalTrigger(spoken)) {
      await runInteractiveGoalFlow(
        context,
        api: api,
        device: device,
        initialCommand: spoken,
      );
      return;
    }

    String reply;
    try {
      final handled = await tryHandleCommand(
        context,
        command: spoken,
        api: api,
        device: device,
        requirePassphraseForMutations: true,
      );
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
    } catch (e) {
      reply = AppI18n.t('Sorry, I could not complete that: $e', 'عذراً، تعذر تنفيذ ذلك: $e');
    }

    await VoiceService.speak(reply, vault: api.local.vault, force: true);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('"$spoken"'),
        content: SingleChildScrollView(child: SelectableText(reply)),
        actions: [
          TextButton(
            onPressed: () {
              VoiceService.stop();
              Navigator.pop(ctx);
            },
            child: Text(AppI18n.t('Close', 'إغلاق')),
          ),
          FilledButton.icon(
            onPressed: () {
              VoiceService.stop();
              Navigator.pop(ctx);
              runQuickVoiceCommand(context, api: api, device: device);
            },
            icon: const Icon(Icons.mic),
            label: Text(AppI18n.t('Ask again', 'اسأل مجدداً')),
          ),
        ],
      ),
    );
  }

  /// Step-by-step voice + tap dialog to add a LifeGoal from any tab via Quick Mic.
  static Future<void> runInteractiveGoalFlow(
    BuildContext context, {
    required ApiClient api,
    required DeviceBridge device,
    String initialCommand = '',
  }) async {
    final session = GoalDraftSession.startFrom(initialCommand);
    final inputCtrl = TextEditingController();
    String promptText = session.currentPrompt;
    await VoiceService.speak(promptText, vault: api.local.vault, force: true);
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> submit(String val) async {
            inputCtrl.clear();
            final next = session.advance(val);
            if (session.cancelled) {
              await VoiceService.speak(next ?? 'Cancelled.', vault: api.local.vault, force: true);
              if (ctx.mounted) Navigator.pop(ctx);
              return;
            }
            if (session.finished) {
              String doneMsg;
              try {
                final created = await api.createGoal(
                  title: session.title,
                  category: session.category,
                  targetDate: session.targetDate,
                  reminderHhmm: session.reminderHhmm,
                  priority: session.priority,
                  horizon: session.horizon,
                );
                doneMsg = AppI18n.t(
                  'Added goal "${created.title}" (${created.priority}, ${created.horizon}) with a reminder at ${created.reminderHhmm}.',
                  'تمت إضافة الهدف "${created.title}" مع تذكير يومي الساعة ${created.reminderHhmm}.',
                );
              } catch (e) {
                doneMsg = AppI18n.t('Could not save the goal: $e', 'تعذر حفظ الهدف: $e');
              }
              await VoiceService.speak(doneMsg, vault: api.local.vault, force: true);
              if (ctx.mounted) Navigator.pop(ctx);
              return;
            }
            promptText = next ?? session.currentPrompt;
            setLocal(() {});
            await VoiceService.speak(promptText, vault: api.local.vault, force: true);
          }

          return AlertDialog(
            title: Text(AppI18n.t('New goal, step by step', 'هدف جديد خطوة بخطوة')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(promptText),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final opt in session.quickOptions)
                        ActionChip(
                          label: Text(opt),
                          onPressed: () => submit(opt),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: inputCtrl,
                    decoration: InputDecoration(
                      labelText: AppI18n.t('Or type your answer…', 'أو اكتب إجابتك…'),
                      border: const OutlineInputBorder(),
                    ),
                    onSubmitted: submit,
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton.icon(
                onPressed: () async {
                  final sp = await device.listenVoiceCommand(prompt: promptText);
                  if (sp.isNotEmpty) await submit(sp);
                },
                icon: const Icon(Icons.mic),
                label: Text(AppI18n.t('Speak', 'تحدث')),
              ),
              FilledButton(
                onPressed: () => submit(inputCtrl.text),
                child: Text(AppI18n.t('Next', 'التالي')),
              ),
            ],
          );
        },
      ),
    );
    Future.delayed(const Duration(milliseconds: 400), inputCtrl.dispose);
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
      bool busy = false;
      final String summaryText = AppI18n.t(
        'From ${msg.senderName}${msg.subject.isNotEmpty ? ' regarding ${msg.subject}' : ''}. '
            'Summary: ${msg.needsSummary}. '
            'Analysis: ${msg.analysis}. '
            'Suggested ${msg.channel} reply: "${msg.suggestedReply}". '
            'Should I go ahead and send it?',
        'من ${msg.senderName}${msg.subject.isNotEmpty ? ' بخصوص ${msg.subject}' : ''}. '
            'الملخص: ${msg.needsSummary}. '
            'التحليل: ${msg.analysis}. '
            'الرد المقترح: "${msg.suggestedReply}". '
            'هل أرسله؟',
      );

      if (!skipFirstPrompt) {
        await VoiceService.speak(
          AppI18n.t(
            'You have $totalCount critical message${totalCount > 1 ? 's' : ''}. '
                'Latest from ${msg.senderName}. '
                'Tell me if you want me to summarize it for you and take action.',
            'لديك $totalCount رسالة حرجة. آخرها من ${msg.senderName}. '
                'هل تريد أن ألخصها وأقترح إجراء؟',
          ),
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
              if (busy) return;
              busy = true;
              setLocal(() {});
              String sentVia;
              try {
                sentVia = await api.sendReply(
                  msg.id,
                  msg.suggestedReply,
                  message: msg,
                );
              } catch (e) {
                busy = false;
                if (ctx.mounted) setLocal(() {});
                await VoiceService.speak(
                  AppI18n.t('Sending failed: $e', 'فشل الإرسال: $e'),
                  vault: api.local.vault,
                  force: true,
                );
                return;
              }
              if (sentVia == 'smtp' || sentVia == 'gmail') {
                await VoiceService.speak(
                  AppI18n.t(
                    'Sent ${msg.channel} reply directly to ${msg.senderName}.',
                    'تم إرسال الرد مباشرة إلى ${msg.senderName}.',
                  ),
                  vault: api.local.vault,
                  force: true,
                );
                if (ctx.mounted) Navigator.pop(ctx);
                return;
              }
              final err = ctx.mounted
                  ? await launchWithNumberFallback(
                      ctx,
                      device: device,
                      channel: msg.channel,
                      address: msg.senderAddress,
                      senderName: msg.senderName,
                      subject: msg.subject.isEmpty ? 'Re: Message' : 'Re: ${msg.subject}',
                      body: msg.suggestedReply,
                    )
                  : await device.launchEmailOrSms(
                      channel: msg.channel,
                      address: msg.senderAddress,
                      senderName: msg.senderName,
                      subject: msg.subject.isEmpty ? 'Re: Message' : 'Re: ${msg.subject}',
                      body: msg.suggestedReply,
                    );
              final msgDone = err ??
                  AppI18n.t(
                    'Opened ${msg.channel} to ${msg.senderName}.',
                    'تم فتح ${msg.channel} إلى ${msg.senderName}.',
                  );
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
                    ? AppI18n.t('Say "Yes, summarize" or "Cancel"…', 'قل "نعم لخص" أو "إلغاء"…')
                    : AppI18n.t('Say "Go ahead" to send, or "No" to cancel…', 'قل "أرسل" للإرسال أو "لا" للإلغاء…'),
              );
              if (spoken.isEmpty) return;
              if (_isNo(spoken)) {
                await VoiceService.speak(
                  AppI18n.t('Okay, cancelled.', 'حسناً، تم الإلغاء.'),
                  vault: api.local.vault,
                  force: true,
                );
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
                      AppI18n.t(
                        'Please include your voice passphrase to confirm sending.',
                        'يرجى قول كلمة الأمان لتأكيد الإرسال.',
                      ),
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
                    ? AppI18n.t('Critical message ($totalCount)', 'رسالة حرجة ($totalCount)')
                    : AppI18n.t('Confirm — ${msg.senderName}', 'تأكيد — ${msg.senderName}'),
              ),
              content: SingleChildScrollView(
                child: Text(
                  stage == 'ask_summarize'
                      ? AppI18n.t(
                          'You have $totalCount critical message(s).\n'
                              'Latest from ${msg.senderName}.\n\n'
                              'Want me to summarize it and suggest an action?',
                          'لديك $totalCount رسالة حرجة.\nآخرها من ${msg.senderName}.\n\n'
                              'هل تريد ملخصاً وإجراءً مقترحاً؟',
                        )
                      : summaryText,
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    VoiceService.stop();
                    Navigator.pop(ctx);
                  },
                  child: Text(AppI18n.t('Not now', 'لاحقاً')),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : listenReply,
                  icon: const Icon(Icons.mic),
                  label: Text(AppI18n.t('Answer by voice', 'رد بالصوت')),
                ),
                if (stage == 'ask_summarize')
                  FilledButton(
                    onPressed: summarizeNow,
                    child: Text(AppI18n.t('Summarize', 'لخص')),
                  )
                else
                  FilledButton(
                    onPressed: busy ? null : approveAndSend,
                    child: Text(AppI18n.t('Send', 'إرسال')),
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

enum GoalStep { title, category, priority, horizon, reminder, targetDate }

/// Step-by-step conversational builder that creates a LifeGoal in Personaa.
class GoalDraftSession {
  GoalStep step = GoalStep.title;
  String title = '';
  String category = 'personal';
  String priority = 'serious';
  String horizon = 'lifetime';
  String reminderHhmm = '09:00';
  String targetDate = '';
  bool finished = false;
  bool cancelled = false;

  static bool isGoalTrigger(String text) {
    final lower = text.toLowerCase().trim();
    return RegExp(
      r'(?:set|add|create|new|start|make|want)\s+(?:a\s+|an\s+|me\s+a\s+)?(?:new\s+)?goal|^(?:أضف|أنشئ|حدد|أريد)\s+هدف|^هدف جديد',
    ).hasMatch(lower);
  }

  static GoalDraftSession startFrom(String initialText) {
    final session = GoalDraftSession();
    final m = RegExp(
      r'goal\s+(?:to|is|called|named|:|\-)?\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(initialText.trim());
    final candidate = (m?.group(1) ?? '').trim();
    if (candidate.length >= 3 &&
        !candidate.toLowerCase().startsWith('for me') &&
        !candidate.toLowerCase().startsWith('please')) {
      session.title = candidate;
      session.step = GoalStep.category;
    }
    return session;
  }

  String get currentPrompt {
    switch (step) {
      case GoalStep.title:
        return AppI18n.t(
          'Sure! Let\'s set up your goal step by step.\nStep 1/6: What goal do you want to achieve? (e.g., Exercise 15 mins daily, Read 12 books)',
          'أكيد! لنضبط هدفك خطوة بخطوة.\nالخطوة 1/6: ما هو الهدف الذي تريد تحقيقه؟ (مثال: تمرين 15 دقيقة يومياً)',
        );
      case GoalStep.category:
        return AppI18n.t(
          'Got it: "$title".\nStep 2/6: Which category fits best — Health, Career, Finance, or Personal?',
          'تم: "$title".\nالخطوة 2/6: أي تصنيف يناسبه — صحة، عمل، مالي، أم شخصي؟',
        );
      case GoalStep.priority:
        return AppI18n.t(
          'Category: $category.\nStep 3/6: How critical is this goal — Critical (4h reminders), Serious (12h), Good to do (24h), or Fun (48h)?',
          'التصنيف: $category.\nالخطوة 3/6: ما درجة الأهمية — حرج (كل 4 ساعات)، مهم/جاد (12 ساعة)، جيد، أم ترفيه؟',
        );
      case GoalStep.horizon:
        return AppI18n.t(
          'Criticality: $priority.\nStep 4/6: What timeline — Daily, Weekly, Monthly, Yearly, or Lifetime?',
          'الأهمية: $priority.\nالخطوة 4/6: ما الإطار الزمني — يومي، أسبوعي، شهري، سنوي، أم حياتي؟',
        );
      case GoalStep.reminder:
        return AppI18n.t(
          'Timeline: $horizon.\nStep 5/6: What daily reminder time works best? (e.g., 07:00, 18:00, or 6 pm)',
          'الإطار الزمني: $horizon.\nالخطوة 5/6: ما وقت التذكير اليومي المناسب؟ (مثال: 07:00 أو 18:00)',
        );
      case GoalStep.targetDate:
        return AppI18n.t(
          'Reminder at $reminderHhmm.\nStep 6/6: Any target date? (e.g., 2026-12-31, or say "None")',
          'التذكير الساعة $reminderHhmm.\nالخطوة 6/6: هل يوجد تاريخ مستهدف؟ (مثال: 2026-12-31 أو قل "لا")',
        );
    }
  }

  List<String> get quickOptions {
    switch (step) {
      case GoalStep.title:
        return AppI18n.isAr
            ? const ['تمرين يومي', 'قراءة 12 كتاب', 'إلغاء']
            : const ['Exercise daily', 'Read 12 books', 'Cancel'];
      case GoalStep.category:
        return AppI18n.isAr
            ? const ['صحة', 'عمل', 'مالي', 'شخصي', 'إلغاء']
            : const ['Health', 'Career', 'Finance', 'Personal', 'Cancel'];
      case GoalStep.priority:
        return AppI18n.isAr
            ? const ['حرج', 'مهم', 'جيد', 'ترفيه', 'إلغاء']
            : const ['Critical', 'Serious', 'Good to do', 'Fun', 'Cancel'];
      case GoalStep.horizon:
        return AppI18n.isAr
            ? const ['يومي', 'أسبوعي', 'شهري', 'سنوي', 'حياتي', 'إلغاء']
            : const ['Daily', 'Weekly', 'Monthly', 'Yearly', 'Lifetime', 'Cancel'];
      case GoalStep.reminder:
        return AppI18n.isAr
            ? const ['07:00', '09:00', '18:00', '20:00', 'إلغاء']
            : const ['07:00', '09:00', '18:00', '20:00', 'Cancel'];
      case GoalStep.targetDate:
        final now = DateTime.now();
        final yearEnd = '${now.month == 12 ? now.year + 1 : now.year}-12-31';
        final in3m = DateTime(now.year, now.month + 3, now.day).toIso8601String().substring(0, 10);
        return AppI18n.isAr
            ? ['لا', in3m, yearEnd, 'إلغاء']
            : ['None', in3m, yearEnd, 'Cancel'];
    }
  }

  /// Processes one conversational turn; returns the next prompt or null when finished.
  String? advance(String input) {
    final trimmed = input.trim();
    final lower = trimmed.toLowerCase();
    if (trimmed.isEmpty) return currentPrompt;
    if (lower == 'cancel' || lower == 'stop' || lower == 'إلغاء' || lower == 'الغاء') {
      cancelled = true;
      return AppI18n.t('Cancelled creating the goal.', 'تم إلغاء إنشاء الهدف.');
    }

    switch (step) {
      case GoalStep.title:
        title = trimmed;
        step = GoalStep.category;
        return currentPrompt;

      case GoalStep.category:
        if (lower.contains('health') || lower.contains('fit') || lower.contains('exercise') || lower.contains('صحة') || lower.contains('رياضة')) {
          category = 'health';
        } else if (lower.contains('career') || lower.contains('work') || lower.contains('learn') || lower.contains('عمل') || lower.contains('مهن')) {
          category = 'career';
        } else if (lower.contains('finan') || lower.contains('money') || lower.contains('save') || lower.contains('مال')) {
          category = 'finance';
        } else if (lower.contains('person') || lower.contains('شخص')) {
          category = 'personal';
        } else {
          return AppI18n.t(
            'Please pick one category: Health, Career, Finance, or Personal (or say Cancel).',
            'اختر تصنيفاً: صحة، عمل، مالي، أو شخصي (أو قل إلغاء).',
          );
        }
        step = GoalStep.priority;
        return currentPrompt;

      case GoalStep.priority:
        if (lower.contains('crit') || lower.contains('urgent') || lower.contains('حرج') || lower.contains('عاجل')) {
          priority = 'critical';
        } else if (lower.contains('ser') || lower.contains('high') || lower.contains('مهم') || lower.contains('جاد')) {
          priority = 'serious';
        } else if (lower.contains('good') || lower.contains('med') || lower.contains('جيد')) {
          priority = 'good_to_do';
        } else if (lower.contains('fun') || lower.contains('low') || lower.contains('ترفيه')) {
          priority = 'fun';
        } else {
          return AppI18n.t(
            'Please pick criticality: Critical, Serious, Good to do, or Fun.',
            'اختر الأهمية: حرج، مهم، جيد، أو ترفيه.',
          );
        }
        step = GoalStep.horizon;
        return currentPrompt;

      case GoalStep.horizon:
        if (lower.contains('dai') || lower.contains('يوم')) {
          horizon = 'daily';
        } else if (lower.contains('week') || lower.contains('أسبوع')) {
          horizon = 'weekly';
        } else if (lower.contains('month') || lower.contains('شهر')) {
          horizon = 'monthly';
        } else if (lower.contains('year') || lower.contains('سن')) {
          horizon = 'yearly';
        } else if (lower.contains('life') || lower.contains('long') || lower.contains('حيا')) {
          horizon = 'lifetime';
        } else {
          return AppI18n.t(
            'Please pick timeline: Daily, Weekly, Monthly, Yearly, or Lifetime.',
            'اختر الإطار الزمني: يومي، أسبوعي، شهري، سنوي، أو حياتي.',
          );
        }
        step = GoalStep.reminder;
        return currentPrompt;

      case GoalStep.reminder:
        var parsed = LocalEngine.parseTimeOfDay(trimmed);
        if (parsed == null) {
          // Accept a bare hour ("7", "٧") as that hour of the day.
          const arDigits = '٠١٢٣٤٥٦٧٨٩';
          var t = trimmed;
          for (var i = 0; i < 10; i++) {
            t = t.replaceAll(arDigits[i], '$i');
          }
          final bare = RegExp(r'^\D*(\d{1,2})\D*$').firstMatch(t);
          final h = int.tryParse(bare?.group(1) ?? '');
          if (h != null && h >= 0 && h <= 23) {
            parsed = '${h.toString().padLeft(2, '0')}:00';
          }
        }
        if (parsed == null) {
          return AppI18n.t(
            'Please give a time like 08:00, 18:00, or 6 pm.',
            'أدخل وقتاً مثل 08:00 أو 18:00 أو 6 مساءً.',
          );
        }
        reminderHhmm = parsed;
        step = GoalStep.targetDate;
        return currentPrompt;

      case GoalStep.targetDate:
        if (lower == 'none' || lower == 'skip' || lower == 'no' || lower == 'لا' || lower == 'تخطي') {
          targetDate = '';
        } else {
          final dm = RegExp(r'\b\d{4}-\d{2}-\d{2}\b').firstMatch(trimmed);
          targetDate = dm != null ? dm.group(0)! : trimmed;
        }
        finished = true;
        return null;
    }
  }
}
