/// Tolerant JSON readers: the PC server, older backups, and the local engine
/// may send ints as bools/strings (or vice versa); never crash the UI on that.
String _s(dynamic v, [String d = '']) => v == null ? d : v.toString();
int _i(dynamic v, [int d = 0]) {
  if (v is int) return v;
  if (v is num) return v.round();
  if (v is bool) return v ? 1 : 0;
  return int.tryParse(v?.toString() ?? '') ?? d;
}

int _pct(dynamic v) {
  final n = _i(v);
  return n < 0 ? 0 : (n > 100 ? 100 : n);
}

int? _iOrNull(dynamic v) => v == null || v.toString().isEmpty ? null : _i(v);
bool _b(dynamic v, [bool d = false]) {
  if (v == null) return d;
  if (v is bool) return v;
  if (v is num) return v != 0;
  final t = v.toString().trim().toLowerCase();
  if (t == 'true' || t == '1' || t == 'yes') return true;
  if (t == 'false' || t == '0' || t == 'no') return false;
  return d;
}

class AssistantProfile {
  final String name;
  final String email;
  final String phone;
  final String sleepStart;
  final String sleepEnd;
  final bool autoAnswerCalls;
  final String city;
  final String country;
  final String twilioPhoneNumber;
  final bool geminiApiKeySet;
  final bool openaiApiKeySet;
  final bool twilioConfigured;
  final bool setupCompleted;
  final String kokoroVoice;
  final bool autoReplyEmails;
  final bool autoReplyMessages;
  final bool appLockEnabled;
  final bool piiMaskingEnabled;
  final String assistantStyle;
  /// Other names people call the owner (comma separated), so a message that greets him by another name is still his.
  final String aliases;
  final String confidentialTerms;
  final bool emailConfigured;
  final String emailUsername;
  final String emailImapHost;
  final String emailSmtpHost;

  const AssistantProfile({
    required this.name,
    required this.email,
    required this.phone,
    required this.sleepStart,
    required this.sleepEnd,
    required this.autoAnswerCalls,
    required this.city,
    required this.country,
    this.twilioPhoneNumber = '',
    this.geminiApiKeySet = false,
    this.openaiApiKeySet = false,
    this.twilioConfigured = false,
    this.setupCompleted = false,
    this.kokoroVoice = 'af_heart',
    this.autoReplyEmails = false,
    this.autoReplyMessages = false,
    this.appLockEnabled = true,
    this.piiMaskingEnabled = true,
    this.assistantStyle = 'mate',
    this.aliases = '',
    this.confidentialTerms = '',
    this.emailConfigured = false,
    this.emailUsername = '',
    this.emailImapHost = '',
    this.emailSmtpHost = '',
  });

  factory AssistantProfile.fromJson(Map<String, dynamic> json) => AssistantProfile(
        name: _s(json['name'], 'User'),
        email: _s(json['email'], ''),
        phone: _s(json['phone'], ''),
        sleepStart: _s(json['sleep_start'], '23:00'),
        sleepEnd: _s(json['sleep_end'], '07:00'),
        autoAnswerCalls: _b(json['auto_answer_calls'], true),
        city: _s(json['city'], 'Riyadh'),
        country: _s(json['country'], 'Saudi Arabia'),
        twilioPhoneNumber: _s(json['twilio_phone_number'], ''),
        geminiApiKeySet: _b(json['gemini_api_key_set'], false),
        openaiApiKeySet: _b(json['openai_api_key_set'], false),
        twilioConfigured: _b(json['twilio_configured'], false),
        setupCompleted: _b(json['setup_completed'], false),
        kokoroVoice: _s(json['kokoro_voice'], 'af_heart'),
        autoReplyEmails: _b(json['auto_reply_emails'], false),
        autoReplyMessages: _b(json['auto_reply_messages'], false),
        appLockEnabled: _b(json['app_lock_enabled'], true),
        piiMaskingEnabled: _b(json['pii_masking_enabled'], true),
        assistantStyle: _s(json['assistant_style'], 'mate'),
        aliases: _s(json['aliases'], ''),
        confidentialTerms: _s(json['confidential_terms'], ''),
        emailConfigured: _b(json['email_configured'], false),
        emailUsername: _s(json['email_username'], ''),
        emailImapHost: _s(json['email_imap_host'], ''),
        emailSmtpHost: _s(json['email_smtp_host'], ''),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'email': email,
        'phone': phone,
        'sleep_start': sleepStart,
        'sleep_end': sleepEnd,
        'auto_answer_calls': autoAnswerCalls ? 1 : 0,
        'city': city,
        'country': country,
      };
}

class AssistantMessage {
  final int id;
  final String channel;
  final String senderName;
  final String senderAddress;
  final String subject;
  final String body;
  final String receivedAt;
  final String analysis;
  final String suggestedReply;
  final bool actionRequired;
  final String status;
  final String intentType;
  final String needsSummary;
  final String transcript;
  final String priority;
  /// Who must act next: 'me' (the owner), 'them' (someone else; the owner is waiting) or 'none'.
  final String actionOwner;
  /// What the message is: info_only | request | question | problem | social ('' when the AI was offline).
  final String messageType;
  /// Exactly what is asked of the owner (empty when nothing is asked).
  final String requestText;
  /// Who the message is for: me | other | other:<name> | everyone | group | unclear ('' for automated mail).
  final String addressedTo;
  /// Ready-made Claude/Gemini prompts when the sender asks for a document (PC mode).
  final List<Map<String, String>> docPrompts;

  /// Every concrete action the message asks: who must do it, what, by when, and whether it is the owner's (PC mode).
  final List<MessageAction> actions;

  /// One concrete suggestion for the owner ("send it today", "wait for Omar").
  final String nextStep;

  /// How the owner is addressed: to | cc | list | named | group | direct ('' for old messages).
  final String addressedRole;
  final String addressedWhy;

  /// The owner is only mentioned in the text, not asked to act.
  final bool mentionedOnly;

  /// The conversation chain this message belongs to, and where it stands now (see ThreadSheet).
  final String threadId;
  final String threadStatus;
  final int threadCount;
  final String threadLabel;
  final String threadLabelAr;

  const AssistantMessage({
    required this.id,
    required this.channel,
    required this.senderName,
    required this.senderAddress,
    required this.subject,
    required this.body,
    required this.receivedAt,
    required this.analysis,
    required this.suggestedReply,
    required this.actionRequired,
    required this.status,
    this.intentType = 'general',
    this.needsSummary = '',
    this.transcript = '',
    String? priority,
    String? actionOwner,
    this.messageType = '',
    this.requestText = '',
    this.addressedTo = '',
    this.docPrompts = const [],
    this.actions = const [],
    this.nextStep = '',
    this.addressedRole = '',
    this.addressedWhy = '',
    this.mentionedOnly = false,
    this.threadId = '',
    this.threadStatus = '',
    this.threadCount = 0,
    this.threadLabel = '',
    this.threadLabelAr = '',
  })  : actionOwner = actionOwner ?? (actionRequired ? 'me' : 'none'),
        priority = priority ??
            (actionRequired
                ? (intentType == 'problem_reported' ? 'critical' : 'action_needed')
                : 'not_important');

  factory AssistantMessage.fromJson(Map<String, dynamic> json) {
    final actionReq = _b(json['action_required'], false);
    final intent = _s(json['intent_type'], 'general');
    final rawPriority = (json['priority'] ?? '').toString().trim();
    final computedPriority = rawPriority.isNotEmpty
        ? rawPriority
        : (actionReq
            ? (intent == 'problem_reported' ? 'critical' : 'action_needed')
            : 'not_important');
    return AssistantMessage(
      id: _i(json['id']),
      channel: _s(json['channel'], 'email'),
      senderName: _s(json['sender_name'], ''),
      senderAddress: _s(json['sender_address'], ''),
      subject: _s(json['subject'], ''),
      body: _s(json['body'], ''),
      receivedAt: _s(json['received_at'], ''),
      analysis: _s(json['analysis'], ''),
      suggestedReply: _s(json['suggested_reply'], ''),
      actionRequired: actionReq,
      status: _s(json['status'], 'unread'),
      intentType: intent,
      needsSummary: _s(json['needs_summary'], ''),
      transcript: _s(json['transcript'], ''),
      priority: computedPriority,
      actionOwner: const ['me', 'them', 'none'].contains(_s(json['action_owner'], ''))
          ? _s(json['action_owner'], '')
          : (actionReq ? 'me' : 'none'),
      messageType: _s(json['message_type'], ''),
      requestText: _s(json['request_text'], ''),
      addressedTo: _s(json['addressed_to'], ''),
      docPrompts: [
        if (json['doc_prompts'] is List)
          for (final e in json['doc_prompts'] as List)
            if (e is Map) {for (final k in e.keys) k.toString(): (e[k] ?? '').toString()},
      ],
      actions: [
        if (json['actions'] is List)
          for (final e in json['actions'] as List)
            if (e is Map) MessageAction.fromJson(Map<String, dynamic>.from(e)),
      ],
      nextStep: _s(json['next_step'], ''),
      addressedRole: _s(json['addressed_role'], ''),
      addressedWhy: _s(json['addressed_why'], ''),
      mentionedOnly: _b(json['mentioned_only'], false),
      threadId: _s(json['thread_id'], ''),
      threadStatus: _s(json['thread_status'], ''),
      threadCount: _i(json['thread_count']),
      threadLabel: _s(json['thread_label'], ''),
      threadLabelAr: _s(json['thread_label_ar'], ''),
    );
  }
}

/// One action a message asks for (PC mode): [who] is "me" for the owner, otherwise the person's name.
class MessageAction {
  final String who;
  final String text;
  final String due;
  final bool mine;

  const MessageAction({required this.who, required this.text, this.due = '', this.mine = false});

  factory MessageAction.fromJson(Map<String, dynamic> json) => MessageAction(
        who: _s(json['who'], ''),
        text: _s(json['do'], ''),
        due: _s(json['due'], ''),
        mine: _b(json['mine'], false),
      );
}

class CallLogEntry {
  final int id;
  final String callSid;
  final String callerNumber;
  final String startedAt;
  final String transcript;
  final int? appointmentId;
  final String status;

  const CallLogEntry({
    required this.id,
    required this.callSid,
    required this.callerNumber,
    required this.startedAt,
    required this.transcript,
    required this.appointmentId,
    required this.status,
  });

  factory CallLogEntry.fromJson(Map<String, dynamic> json) => CallLogEntry(
        id: _i(json['id']),
        callSid: _s(json['call_sid'], ''),
        callerNumber: _s(json['caller_number'], ''),
        startedAt: _s(json['started_at'], ''),
        transcript: _s(json['transcript'], ''),
        appointmentId: _iOrNull(json['appointment_id']),
        status: _s(json['status'], ''),
      );
}

class AppointmentEntry {
  final int id;
  final String title;
  final String withPerson;
  final String startIso;
  final String endIso;
  final String source;

  const AppointmentEntry({
    required this.id,
    required this.title,
    required this.withPerson,
    required this.startIso,
    required this.endIso,
    required this.source,
  });

  factory AppointmentEntry.fromJson(Map<String, dynamic> json) => AppointmentEntry(
        id: _i(json['id']),
        title: _s(json['title'], ''),
        withPerson: _s(json['with_person'], ''),
        startIso: _s(json['start_iso'], ''),
        endIso: _s(json['end_iso'], ''),
        source: _s(json['source'], 'manual'),
      );
}

class LifeGoal {
  final int id;
  final String title;
  final String category;
  final String targetDate;
  final int progressPct;
  final String reminderHhmm;
  final String lastTip;
  final String status;
  final String priority;
  final String horizon;

  const LifeGoal({
    required this.id,
    required this.title,
    required this.category,
    required this.targetDate,
    required this.progressPct,
    required this.reminderHhmm,
    required this.lastTip,
    required this.status,
    this.priority = 'serious',
    this.horizon = 'lifetime',
  });

  factory LifeGoal.fromJson(Map<String, dynamic> json) => LifeGoal(
        id: _i(json['id']),
        title: _s(json['title'], ''),
        category: _s(json['category'], 'personal'),
        targetDate: _s(json['target_date'], ''),
        progressPct: _pct(json['progress_pct']),
        reminderHhmm: _s(json['reminder_hhmm'], '09:00'),
        lastTip: _s(json['last_tip'], ''),
        status: _s(json['status'], 'active'),
        priority: _s(json['priority'], 'serious'),
        horizon: _s(json['horizon'], 'lifetime'),
      );
}
