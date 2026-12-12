/// Rule-based triage for incoming messages: marketing, automated notifications and
/// business / toll-free numbers must not be marked as needing attention.
/// Mirrored in backend/pc_server.py (`_classify_message`) - keep both in sync.
enum MessageKind { marketing, commercial, automated, automatedImportant, human }

class MessageTriage {
  final MessageKind kind;
  final bool urgent;
  final bool incident;
  final bool ask;
  const MessageTriage(this.kind, {this.urgent = false, this.incident = false, this.ask = false});

  /// Nothing to answer: marketing, business numbers and automated notices.
  bool get noReply => kind != MessageKind.human;
}

class MessageRules {
  static const _countryCodes = ['966', '971', '965', '974', '973', '968', '962', '20', '44', '1'];
  static const _tollPrefixes = ['800', '900', '920', '921', '888', '877', '866', '855', '844', '833'];

  static final _noReply = RegExp(
    r'(?:^|[._\-+])(?:no[-_.]?reply|do[-_.]?not[-_.]?reply|donotreply|mailer[-_.]?daemon|bounces?)(?:[._\-+@]|$)',
    caseSensitive: false,
  );
  static final _mktLocal = RegExp(
    r'(?:^|[._\-+])(?:newsletters?|news|marketing|promo|promos|promotions?|offers?|deals?|campaigns?|mailer|mailing|'
    r'digest|rewards?|loyalty|sales|store|shop|surveys?|weekly|daily|updates?|hello|team|info|events?|webinars?)(?:[._\-+@]|$)',
    caseSensitive: false,
  );
  static final _mktDomain = RegExp(
    r'@(?:e|em|email|emails|mail|mkt|marketing|news|newsletter|newsletters|promo|offers|go|click|campaign|send)\.',
    caseSensitive: false,
  );
  static const _mktStrong = [
    'unsubscribe', 'opt out of', 'opt-out', 'manage your preferences', 'manage preferences', 'email preferences',
    'view in browser', 'view this email in', 'view online', 'you are receiving this', "you're receiving this",
    'update your preferences', 'إلغاء الاشتراك', 'الغاء الاشتراك', 'لإلغاء الاشتراك', 'لالغاء الاشتراك', 'إلغاء اشتراكك',
  ];
  static const _mktWeak = [
    '% off', 'save up to', 'sale', 'limited time', 'limited offer', 'exclusive offer', 'special offer', 'discount',
    'coupon', 'promo code', 'voucher', 'free shipping', 'shop now', 'buy now', 'order now', 'book now', 'get yours',
    "don't miss", 'last chance', 'ends today', 'ends tonight', 'ends soon', 'flash sale', 'black friday', 'cyber monday',
    'new arrivals', 'best deals', 'deal of the', 'giveaway', 'free trial', 'upgrade now', 'claim your', 'newsletter',
    'webinar', 'register now', 'bundle', 'exclusive', '% خصم', 'خصم', 'خصومات', 'تخفيضات', 'عرض خاص', 'عروض',
    'عرض محدود', 'كوبون', 'قسيمة', 'تسوق الآن', 'اشتري الآن', 'احجز الآن', 'لفترة محدودة', 'هدية', 'مجاناً', 'مجانا',
    'سحب', 'اشترك الآن', 'سجل الآن', 'نشرة',
  ];
  static const _autoPhrases = [
    'do not reply to this', "don't reply to this", 'do not respond to this', 'this is an automated', 'automatically generated',
    'auto-generated', 'this mailbox is not monitored', 'unmonitored', 'رسالة تلقائية', 'لا ترد على هذه', 'هذا بريد آلي',
  ];
  static const _autoImportant = [
    'security alert', 'suspicious', 'new sign-in', 'new login', 'sign-in attempt', 'password reset', 'password was changed',
    'verification code', 'one-time', 'one time password', 'otp', 'payment failed', 'payment declined', 'payment unsuccessful',
    'overdue', 'past due', 'bill is due', 'invoice due', 'invitation:', 'invited you', 'meeting request', 'تنبيه أمني',
    'رمز التحقق', 'كلمة المرور', 'فشل', 'متأخر', 'مستحق', 'دعوة',
  ];
  static const _urgentWords = [
    'urgent', 'asap', 'immediately', 'emergency', 'right now', 'as soon as possible', 'عاجل', 'طارئ', 'فوراً', 'فورا', 'مستعجل', 'حالاً',
  ];
  static const _incidentWords = [
    'outage', 'server down', 'is down', 'are down', 'production down', 'data loss', 'breach', 'hacked', 'fire ', 'accident',
    'hospital', 'injured', 'critical failure', 'عطل', 'حادث', 'حريق', 'اختراق', 'توقف النظام', 'إصابة', 'طارئ',
  ];
  static const _askWords = [
    'please', 'can you', 'could you', 'would you', 'need you', 'i need', 'let me know', 'confirm', 'approve', 'sign ',
    'deadline', 'by tomorrow', 'by today', 'by end of', 'waiting for', 'kindly', 'meeting', 'schedule', 'appointment',
    'هل يمكن', 'هل تستطيع', 'أرجو', 'ارجو', 'يرجى', 'مطلوب', 'تأكيد', 'اعتماد', 'موعد', 'اجتماع', 'بحاجة',
  ];

  static bool _any(String low, List<String> words) => words.any(low.contains);

  /// Brand-style alphanumeric SMS sender ID such as "ALRAJHI" or "STC-PAY" (not a person's name).
  static bool isSenderId(String raw) {
    final t = raw.trim();
    return RegExp(r'^[A-Z0-9][A-Z0-9 _.\-]{2,14}$').hasMatch(t) && RegExp(r'[A-Z]').allMatches(t).length >= 3;
  }

  /// True for toll-free / business / short-code numbers (800, 900, 920 ...) and brand sender IDs.
  static bool isCommercialNumber(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return false;
    final digits = s.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 3) return isSenderId(s);
    if (RegExp(r'[A-Za-z]{3,}').hasMatch(s) && digits.length < 7) return isSenderId(s);
    if (digits.length <= 6) return true;
    var d = digits.startsWith('00') ? digits.substring(2) : digits;
    for (final cc in _countryCodes) {
      if (d.startsWith(cc) && d.length > cc.length + 6) {
        d = d.substring(cc.length);
        break;
      }
    }
    d = d.replaceFirst(RegExp(r'^0+'), '');
    return _tollPrefixes.any(d.startsWith) && d.length >= 8 && d.length <= 10;
  }

  static MessageTriage classify({
    required String channel,
    required String senderName,
    required String senderAddress,
    required String subject,
    required String body,
    bool bulk = false,
    Iterable<String> labels = const [],
  }) {
    final chan = channel.toLowerCase();
    final low = '$subject\n$body'.toLowerCase();
    var addr = senderAddress.toLowerCase();
    if (!RegExp(r'[\w.+\-]+@[\w\-]+\.').hasMatch(addr)) {
      final m = RegExp(r"[\w.+\-']+@[\w\-]+(?:\.[\w\-]+)+").firstMatch(senderName);
      if (m != null) addr = m.group(0)!.toLowerCase();
    }
    final lbl = labels.map((e) => e.toUpperCase()).toSet();

    if (const ['sms', 'whatsapp', 'call', 'voice_note', 'telegram'].contains(chan)) {
      for (final src0 in [senderAddress, senderName]) {
        final src = src0.trim();
        if (src.isNotEmpty && isCommercialNumber(src)) {
          if (_any(low, _autoImportant)) return const MessageTriage(MessageKind.automatedImportant);
          if (isSenderId(src)) return const MessageTriage(MessageKind.automated);
          return const MessageTriage(MessageKind.commercial);
        }
      }
    }

    var score = 0;
    if (bulk) score += 3;
    if (lbl.contains('CATEGORY_PROMOTIONS')) score += 4;
    if (lbl.contains('CATEGORY_SOCIAL') || lbl.contains('CATEGORY_FORUMS')) score += 3;
    final local = addr.contains('@') ? addr.split('@').first : '';
    if (local.isNotEmpty && _mktLocal.hasMatch(local)) score += 2;
    if (addr.isNotEmpty && _mktDomain.hasMatch(addr)) score += 1;
    if (_any(low, _mktStrong)) score += 2;
    final weak = _mktWeak.where(low.contains).length;
    score += weak > 3 ? 3 : weak;
    if (lbl.contains('CATEGORY_UPDATES')) score += 1;
    if (score >= 3) return const MessageTriage(MessageKind.marketing);

    final automated =
        (addr.isNotEmpty && _noReply.hasMatch(addr)) || _any(low, _autoPhrases) || lbl.contains('CATEGORY_UPDATES');
    if (automated) {
      return MessageTriage(_any(low, _autoImportant) ? MessageKind.automatedImportant : MessageKind.automated);
    }
    return MessageTriage(
      MessageKind.human,
      urgent: _any(low, _urgentWords),
      incident: _any(low, _incidentWords),
      ask: low.contains('?') || low.contains('؟') || _any(low, _askWords),
    );
  }
}

/// Shared writing standard for every message the assistant drafts (mirrors agent_tools.WRITING_GUIDE).
const String kWritingGuide = r'''WRITING STANDARD (apply to every message you write for the user):
- Mirror the language of the person you answer. Never mix languages in one message.
- Arabic: natural, polite Modern Standard Arabic with a light Gulf business tone; correct grammar, no literal translation, no slang unless the sender used it; open with the right greeting (السلام عليكم for greetings, تحية طيبة وبعد for formal email), close with شاكرين لكم / مع خالص التحية. Use Arabic punctuation (،؟) and no emojis in formal mail.
- English: plain, warm and direct; short sentences; no filler such as 'I hope this email finds you well'; one clear ask or answer per paragraph.
- Answer the actual question first, then add the next step with a date or time when one exists. Mention specifics from the original message.
- Never invent facts, prices, dates or commitments. If something is unknown, say you will confirm.
- Match formality to the sender: formal for managers, clients and vendors; friendly for friends and family.
- Keep it brief: 2-5 sentences for chat and SMS, up to 3 short paragraphs for email. Sign with the owner's first name when it is an email.''';
