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
    this.confidentialTerms = '',
    this.emailConfigured = false,
    this.emailUsername = '',
    this.emailImapHost = '',
    this.emailSmtpHost = '',
  });

  factory AssistantProfile.fromJson(Map<String, dynamic> json) => AssistantProfile(
        name: (json['name'] ?? 'User') as String,
        email: (json['email'] ?? '') as String,
        phone: (json['phone'] ?? '') as String,
        sleepStart: (json['sleep_start'] ?? '23:00') as String,
        sleepEnd: (json['sleep_end'] ?? '07:00') as String,
        autoAnswerCalls: (json['auto_answer_calls'] ?? 1) == 1,
        city: (json['city'] ?? 'Riyadh') as String,
        country: (json['country'] ?? 'Saudi Arabia') as String,
        twilioPhoneNumber: (json['twilio_phone_number'] ?? '') as String,
        geminiApiKeySet: (json['gemini_api_key_set'] ?? false) as bool,
        openaiApiKeySet: (json['openai_api_key_set'] ?? false) as bool,
        twilioConfigured: (json['twilio_configured'] ?? false) as bool,
        setupCompleted: (json['setup_completed'] ?? 0) == 1,
        kokoroVoice: (json['kokoro_voice'] ?? 'af_heart') as String,
        autoReplyEmails: (json['auto_reply_emails'] ?? 0) == 1,
        autoReplyMessages: (json['auto_reply_messages'] ?? 0) == 1,
        appLockEnabled: (json['app_lock_enabled'] ?? 1) == 1,
        piiMaskingEnabled: (json['pii_masking_enabled'] ?? 1) == 1,
        assistantStyle: (json['assistant_style'] ?? 'mate') as String,
        confidentialTerms: (json['confidential_terms'] ?? '') as String,
        emailConfigured: (json['email_configured'] ?? false) as bool,
        emailUsername: (json['email_username'] ?? '') as String,
        emailImapHost: (json['email_imap_host'] ?? '') as String,
        emailSmtpHost: (json['email_smtp_host'] ?? '') as String,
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
  }) : priority = priority ??
            (actionRequired
                ? (intentType == 'problem_reported' ? 'critical' : 'action_needed')
                : 'not_important');

  factory AssistantMessage.fromJson(Map<String, dynamic> json) {
    final actionReq = (json['action_required'] ?? 0) == 1;
    final intent = (json['intent_type'] ?? 'general') as String;
    final rawPriority = (json['priority'] ?? '').toString().trim();
    final computedPriority = rawPriority.isNotEmpty
        ? rawPriority
        : (actionReq
            ? (intent == 'problem_reported' ? 'critical' : 'action_needed')
            : 'not_important');
    return AssistantMessage(
      id: json['id'] as int,
      channel: (json['channel'] ?? 'email') as String,
      senderName: (json['sender_name'] ?? '') as String,
      senderAddress: (json['sender_address'] ?? '') as String,
      subject: (json['subject'] ?? '') as String,
      body: (json['body'] ?? '') as String,
      receivedAt: (json['received_at'] ?? '') as String,
      analysis: (json['analysis'] ?? '') as String,
      suggestedReply: (json['suggested_reply'] ?? '') as String,
      actionRequired: actionReq,
      status: (json['status'] ?? 'unread') as String,
      intentType: intent,
      needsSummary: (json['needs_summary'] ?? '') as String,
      transcript: (json['transcript'] ?? '') as String,
      priority: computedPriority,
    );
  }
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
        id: json['id'] as int,
        callSid: (json['call_sid'] ?? '') as String,
        callerNumber: (json['caller_number'] ?? '') as String,
        startedAt: (json['started_at'] ?? '') as String,
        transcript: (json['transcript'] ?? '') as String,
        appointmentId: json['appointment_id'] as int?,
        status: (json['status'] ?? '') as String,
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
        id: json['id'] as int,
        title: (json['title'] ?? '') as String,
        withPerson: (json['with_person'] ?? '') as String,
        startIso: (json['start_iso'] ?? '') as String,
        endIso: (json['end_iso'] ?? '') as String,
        source: (json['source'] ?? 'manual') as String,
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
        id: json['id'] as int,
        title: (json['title'] ?? '') as String,
        category: (json['category'] ?? 'personal') as String,
        targetDate: (json['target_date'] ?? '') as String,
        progressPct: (json['progress_pct'] ?? 0) as int,
        reminderHhmm: (json['reminder_hhmm'] ?? '09:00') as String,
        lastTip: (json['last_tip'] ?? '') as String,
        status: (json['status'] ?? 'active') as String,
        priority: (json['priority'] ?? 'serious') as String,
        horizon: (json['horizon'] ?? 'lifetime') as String,
      );
}
