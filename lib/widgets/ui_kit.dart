import 'dart:async';

import 'package:material_ui/material_ui.dart';
import '../services/app_i18n.dart';

/// Shared look & helpers so every screen speaks the same visual language.
class Ui {
  static const double gap = 12;

  static String two(int n) => n.toString().padLeft(2, '0');

  /// "Today 14:05", "Yesterday 09:10", "Tomorrow 10:00" or "2026-12-09 18:30".
  static String friendlyTime(String iso) {
    final dt = DateTime.tryParse(iso);
    if (dt == null) return iso.replaceFirst('T', ' ');
    final now = DateTime.now();
    final day = DateTime(dt.year, dt.month, dt.day);
    final today = DateTime(now.year, now.month, now.day);
    final hm = '${two(dt.hour)}:${two(dt.minute)}';
    final diff = day.difference(today).inDays;
    if (diff == 0) return AppI18n.t('Today $hm', 'اليوم $hm');
    if (diff == -1) return AppI18n.t('Yesterday $hm', 'أمس $hm');
    if (diff == 1) return AppI18n.t('Tomorrow $hm', 'غداً $hm');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} $hm';
  }

  static String hhmm(TimeOfDay t) => '${two(t.hour)}:${two(t.minute)}';

  static TimeOfDay parseHhmm(String v, {TimeOfDay fallback = const TimeOfDay(hour: 9, minute: 0)}) {
    final p = v.split(':');
    final h = int.tryParse(p.isNotEmpty ? p[0].trim() : '');
    final m = int.tryParse(p.length > 1 ? p[1].trim() : '');
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return fallback;
    return TimeOfDay(hour: h, minute: m);
  }

  static Future<String?> pickTime(BuildContext context, String current) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: parseHhmm(current),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    return picked == null ? null : hhmm(picked);
  }

  static Future<bool> confirm(
    BuildContext context, {
    required String title,
    String message = '',
    String? confirmLabel,
    bool destructive = false,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: message.isEmpty ? null : Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppI18n.t('Cancel', 'إلغاء')),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                    foregroundColor: Theme.of(ctx).colorScheme.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel ?? AppI18n.t('OK', 'موافق')),
          ),
        ],
      ),
    );
    return ok == true;
  }

  static void toast(BuildContext context, String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
  }

  /// Strips "Exception: " so errors read like sentences.
  static String err(Object e) {
    if (e is TimeoutException) {
      return AppI18n.t(
        'The PC Server took too long to answer. It may be busy syncing a large mailbox — tap Retry in a moment.',
        'خادم الكمبيوتر تأخر في الرد. ربما يزامن بريداً كبيراً — اضغط إعادة المحاولة بعد قليل.',
      );
    }
    return e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
  }

  // ---- Messages ----

  static String priorityLabel(String p) {
    switch (p) {
      case 'critical':
        return AppI18n.t('Critical', 'حرج');
      case 'action_needed':
        return AppI18n.t('Action needed', 'يحتاج إجراء');
      case 'attention':
        return AppI18n.t('Attention', 'متابعة');
      default:
        return AppI18n.t('Low', 'غير مهم');
    }
  }

  static Color priorityColor(String p, ColorScheme cs) {
    switch (p) {
      case 'critical':
        return const Color(0xFFD32F2F);
      case 'action_needed':
        return const Color(0xFFEF6C00);
      case 'attention':
        return const Color(0xFFF9A825);
      default:
        return cs.outline;
    }
  }

  static IconData channelIcon(String channel) {
    switch (channel) {
      case 'email':
        return Icons.mail_outline;
      case 'whatsapp':
        return Icons.chat_outlined;
      case 'sms':
        return Icons.sms_outlined;
      case 'telegram':
        return Icons.send_outlined;
      case 'teams':
        return Icons.groups_outlined;
      case 'voice_note':
        return Icons.mic_none;
      default:
        return Icons.message_outlined;
    }
  }

  static String channelLabel(String channel) {
    switch (channel) {
      case 'email':
        return AppI18n.t('Email', 'بريد');
      case 'whatsapp':
        return AppI18n.t('WhatsApp', 'واتساب');
      case 'sms':
        return AppI18n.t('SMS', 'رسالة نصية');
      case 'telegram':
        return AppI18n.t('Telegram', 'تيليجرام');
      case 'teams':
        return AppI18n.t('Teams', 'تيمز');
      case 'voice_note':
        return AppI18n.t('Voice note', 'رسالة صوتية');
      default:
        return channel;
    }
  }

  // ---- Goals ----

  static String goalPriorityLabel(String p) {
    switch (p) {
      case 'critical':
        return AppI18n.t('Critical', 'حرج');
      case 'serious':
        return AppI18n.t('Serious', 'مهم');
      case 'good_to_do':
        return AppI18n.t('Good to do', 'جيد');
      case 'fun':
        return AppI18n.t('Fun', 'ترفيه');
      default:
        return p;
    }
  }

  static Color goalPriorityColor(String p) {
    switch (p) {
      case 'critical':
        return const Color(0xFFD32F2F);
      case 'serious':
        return const Color(0xFFEF6C00);
      case 'fun':
        return const Color(0xFF2E7D32);
      default:
        return const Color(0xFF1565C0);
    }
  }

  static String horizonLabel(String h) {
    switch (h) {
      case 'daily':
        return AppI18n.t('Daily', 'يومي');
      case 'weekly':
        return AppI18n.t('Weekly', 'أسبوعي');
      case 'monthly':
        return AppI18n.t('Monthly', 'شهري');
      case 'yearly':
        return AppI18n.t('Yearly', 'سنوي');
      default:
        return AppI18n.t('Life goal', 'هدف حياة');
    }
  }

  static String categoryLabel(String c) {
    switch (c) {
      case 'health':
        return AppI18n.t('Health', 'صحة');
      case 'career':
        return AppI18n.t('Career', 'عمل');
      case 'finance':
        return AppI18n.t('Finance', 'مالي');
      default:
        return AppI18n.t('Personal', 'شخصي');
    }
  }

  static IconData categoryIcon(String category) {
    switch (category) {
      case 'health':
        return Icons.fitness_center;
      case 'career':
        return Icons.school_outlined;
      case 'finance':
        return Icons.savings_outlined;
      default:
        return Icons.flag_outlined;
    }
  }
}

/// Small rounded label used for priority/source/status.
class Pill extends StatelessWidget {
  final String text;
  final Color color;
  final IconData? icon;

  const Pill(this.text, {super.key, required this.color, this.icon});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;

  const SectionTitle(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 16, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.primary,
                  ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message = '',
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 34,
            backgroundColor: cs.primaryContainer,
            child: Icon(icon, size: 34, color: cs.onPrimaryContainer),
          ),
          const SizedBox(height: 16),
          Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
          if (message.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    );
  }
}

class ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const ErrorState({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      icon: Icons.cloud_off,
      title: AppI18n.t('Something went wrong', 'حدث خطأ'),
      message: message,
      action: FilledButton.icon(
        onPressed: onRetry,
        icon: const Icon(Icons.refresh),
        label: Text(AppI18n.t('Try again', 'إعادة المحاولة')),
      ),
    );
  }
}
