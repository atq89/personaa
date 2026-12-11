import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:personaa/main.dart';
import 'package:personaa/services/api_client.dart';
import 'package:personaa/services/local_engine.dart';
import 'package:personaa/services/pii_guard.dart';
import 'package:personaa/services/voice_assistant.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('App builds without crashing', (WidgetTester tester) async {
    await tester.pumpWidget(const PersonalAssistantApp());
    expect(find.byType(PersonalAssistantApp), findsOneWidget);
  });

  test('Standalone LocalEngine handles messages, goals, sleep hours, and calls',
      () async {
    final engine = LocalEngine();
    await engine.updateProfile({'name': 'Ahmed', 'setup_completed': 1});

    expect(
      engine.isInSleepHours(DateTime(2026, 12, 9, 23, 30), '23:00', '07:00'),
      isTrue,
    );
    expect(
      engine.isInSleepHours(DateTime(2026, 12, 10, 10, 0), '23:00', '07:00'),
      isFalse,
    );

    final msg = await engine.ingestMessage(
      channel: 'whatsapp',
      senderName: 'Khalid',
      senderAddress: '+966500',
      subject: '',
      body: 'عندنا مشكلة عطل في النظام',
      externalId: 'wa-1',
    );
    expect(msg.intentType, 'problem_reported');
    expect(msg.actionRequired, isTrue);

    final goal = await engine.createGoal(
      title: 'Read 12 books',
      category: 'career',
      targetDate: '2026-12-31',
      reminderHhmm: '20:00',
    );
    expect(goal.lastTip.isNotEmpty, isTrue);

    final call1 = await engine.freeCallTurn(
      callSid: 'c1',
      callerNumber: '+966555',
      speech: '',
    );
    expect(call1['say'].toString(), contains('Ahmed'));

    final call2 = await engine.freeCallTurn(
      callSid: 'c1',
      callerNumber: '+966555',
      speech: 'مرحباً أريد حجز موعد',
    );
    expect(call2['say'].toString(), isNotEmpty);

    final reply = await engine.askAgent('Summarize my messages and calls');
    expect(reply, contains('Khalid'));

    final trackReply = await engine.askAgent(
      'Find walking and running tracks near me',
      lat: 24.7136,
      lon: 46.6753,
    );
    expect(trackReply, contains('24.7136'));

    final devReply = await engine.askAgent('Check my AC, smart TV, and car');
    expect(devReply, contains('Home Assistant'));

    final voiceMsg = await engine.ingestVoiceMessage(
      channel: 'whatsapp',
      senderName: 'Lina',
      senderAddress: '+966511',
      audioBytes: Uint8List.fromList([1, 2, 3, 4]),
    );
    expect(voiceMsg.transcript, isNotEmpty);

    final briefing = await engine.buildDailyBriefing(lat: 24.7136, lon: 46.6753);
    expect(briefing, isNotEmpty);

    final masked = PiiGuard.mask(
      'Call Ahmed at +966501234567 or ahmed@example.com, ID 1234567890 on 2026-12-09',
      knownNames: ['Ahmed'],
    );
    expect(masked.maskedText, isNot(contains('ahmed@example.com')));
    expect(masked.maskedText, isNot(contains('+966501234567')));
    expect(masked.maskedText, isNot(contains('1234567890')));
    expect(masked.maskedText, isNot(contains('Ahmed')));
    expect(masked.maskedText, contains('2026-12-09'));
    expect(
      PiiGuard.unmask(masked.maskedText, masked.tokenMap),
      'Call Ahmed at +966501234567 or ahmed@example.com, ID 1234567890 on 2026-12-09',
    );

    final prefs = await SharedPreferences.getInstance();
    final storedMsgs = prefs.getString('pa_messages') ?? '';
    expect(storedMsgs.startsWith('enc_v1:'), isTrue);
    expect(storedMsgs, isNot(contains('Khalid')));

    await engine.bookAppointment(
      title: 'Deep Work',
      withPerson: 'Team',
      startIso: '2026-12-10T10:00',
    );
    final mem = await engine.getLifestyleMemory();
    expect((mem['frequent_contacts'] as Map)['Khalid'], 1);
    expect(mem['preferred_hours'], contains('10:00'));

    final judgment = await engine.judgeGoalAlignment('Meeting at 20:00');
    expect(judgment, contains('Conflict warning'));

    final backupJson = await engine.exportEncryptedBackup('StrongPass99');
    expect(backupJson, isNot(contains('Khalid')));
    expect(backupJson, isNot(contains('Read 12 books')));

    // Simulate brand-new wiped device
    SharedPreferences.setMockInitialValues({});
    final newPhoneEngine = LocalEngine();
    await expectLater(
      newPhoneEngine.importEncryptedBackup('WrongPass', backupJson),
      throwsException,
    );
    await newPhoneEngine.importEncryptedBackup('StrongPass99', backupJson);
    final restoredMsgs = await newPhoneEngine.fetchMessages();
    final restoredGoals = await newPhoneEngine.fetchGoals();
    expect(restoredMsgs.length, 2);
    expect(restoredGoals.first.title, 'Read 12 books');

    await newPhoneEngine.updateProfile({'assistant_style': 'coach'});
    await newPhoneEngine.createGoal(
      title: 'Play guitar',
      category: 'personal',
      targetDate: '',
      reminderHhmm: '21:00',
      priority: 'fun',
    );
    await newPhoneEngine.createGoal(
      title: 'Pass medical exam',
      category: 'career',
      targetDate: '2026-12-20',
      reminderHhmm: '08:00',
      priority: 'critical',
      horizon: 'weekly',
    );
    final sorted = await newPhoneEngine.fetchGoals();
    expect(sorted.first.priority, 'critical');
    expect(sorted.first.horizon, 'weekly');
    expect(sorted.last.priority, 'fun');
    expect(sorted.first.lastTip, contains("Let's push on"));
    final align = await newPhoneEngine.judgeGoalAlignment('Check schedule');
    expect(align, contains('weekly'));
    // Fresh goals created just now should not trigger another tip right away.
    expect(await newPhoneEngine.maybeRefreshPeriodicGoalTips(), isNull);

    // Duplicate message prevention (even if externalId differs on notification re-post)
    final m1 = await newPhoneEngine.ingestMessage(
      channel: 'whatsapp',
      senderName: 'Sara',
      senderAddress: 'Sara',
      subject: '',
      body: 'Please approve invoice #44 today',
      externalId: 'wa-100',
    );
    final m2 = await newPhoneEngine.ingestMessage(
      channel: 'whatsapp',
      senderName: 'Sara',
      senderAddress: 'Sara',
      subject: '',
      body: 'Please approve invoice #44 today',
      externalId: 'wa-101',
    );
    expect(m2.id, m1.id);

    // Email addressed to someone else (owner CC'd) -> not_important & actionRequired false
    await newPhoneEngine.updateProfile({'name': 'Ahmed', 'email': 'ahmed@co.com'});
    final ccEmail = await newPhoneEngine.ingestMessage(
      channel: 'email',
      senderName: 'Finance',
      senderAddress: 'fin@co.com',
      subject: 'Urgent approval needed',
      body: 'Hi Khalid, please confirm the PO today.',
      externalId: 'mail-cc-1',
      toHeader: 'khalid@co.com',
      ccHeader: 'ahmed@co.com',
    );
    expect(ccEmail.actionRequired, isFalse);
    expect(ccEmail.priority, 'not_important');

    // Business & confidential masking (IBAN, CR, VAT, Company, Custom Term)
    const bizText =
        'Pay Acme Trading LLC (CR: 1010456789, VAT: 310123456700003) to IBAN SA0380000000608010167519 for Project Falcon.';
    final bizMask = PiiGuard.mask(bizText, confidentialTerms: ['Project Falcon']);
    expect(bizMask.maskedText, isNot(contains('Acme Trading LLC')));
    expect(bizMask.maskedText, isNot(contains('1010456789')));
    expect(bizMask.maskedText, isNot(contains('310123456700003')));
    expect(bizMask.maskedText, isNot(contains('SA0380000000608010167519')));
    expect(bizMask.maskedText, isNot(contains('Project Falcon')));
    expect(PiiGuard.unmask(bizMask.maskedText, bizMask.tokenMap), bizText);

    // Step-by-step interactive goal session
    expect(GoalDraftSession.isGoalTrigger('Set a new goal'), isTrue);
    final draft = GoalDraftSession.startFrom('Set a goal to exercise 15 mins');
    expect(draft.step, GoalStep.category);
    expect(draft.advance('Health'), contains('critical'));
    expect(draft.advance('Critical'), contains('timeline'));
    expect(draft.advance('Daily'), contains('reminder time'));
    expect(draft.advance('6 pm'), contains('target date'));
    expect(draft.advance('None'), isNull);
    expect(draft.finished, isTrue);
    expect(draft.reminderHhmm, '18:00');
    expect(draft.priority, 'critical');
  });

  test('Time parsing, yes/no detection and URL normalization', () async {
    expect(LocalEngine.parseTimeOfDay('remind me at 18:00'), '18:00');
    expect(LocalEngine.parseTimeOfDay('set reminder 7:30 pm'), '19:30');
    expect(LocalEngine.parseTimeOfDay('ذكرني ٦ مساءً'), '18:00');
    expect(LocalEngine.parseTimeOfDay('meeting on 2026-12-11 10:30'), '10:30');
    expect(LocalEngine.parseTimeOfDay('buy 6 apples'), isNull);

    expect(VoiceAssistant.isNo('السلام عليكم'), isFalse);
    expect(VoiceAssistant.isNo('I know'), isFalse);
    expect(VoiceAssistant.isYes('please book it'), isFalse);
    expect(VoiceAssistant.isYes('yes go ahead'), isTrue);
    expect(VoiceAssistant.isNo('no, cancel'), isTrue);
    expect(VoiceAssistant.isYes('نعم أرسل'), isTrue);

    expect(ApiClient.normalizeUrl(' abc.trycloudflare.com/ '), 'https://abc.trycloudflare.com');
    expect(ApiClient.normalizeUrl('192.168.1.5:8787'), 'http://192.168.1.5:8787');
    expect(ApiClient.normalizeUrl(''), '');

    final pair = ApiClient.parsePairingCode(
      'personaa://pair?url=https%3A%2F%2Fabc.trycloudflare.com&token=tok-123',
    );
    expect(pair?.url, 'https://abc.trycloudflare.com');
    expect(pair?.token, 'tok-123');
    expect(ApiClient.parsePairingCode('{"url":"abc.trycloudflare.com","token":"t"}')?.url,
        'https://abc.trycloudflare.com');
    expect(ApiClient.parsePairingCode('https://example.com'), isNull);
    expect(ApiClient.parsePairingCode('personaa://pair?url=https%3A%2F%2Fx.com'), isNull);

    // Deleting a goal and messages; backup keeps IDs unique after restore.
    SharedPreferences.setMockInitialValues({});
    final engine = LocalEngine();
    final m = await engine.ingestMessage(
      channel: 'sms',
      senderName: 'Omar',
      senderAddress: '+966500000001',
      subject: '',
      body: 'FYI the report is uploaded',
    );
    await engine.setMessageStatus(m.id, 'done');
    expect((await engine.fetchMessages()).first.status, 'done');
    await engine.deleteMessage(m.id);
    expect(await engine.fetchMessages(), isEmpty);
  });
  test('Sender keys, bulk message actions and ignored senders', () async {
    expect(LocalEngine.senderKey('Ali Hassan <Ali@Corp.com>', ''), 'ali@corp.com');
    expect(LocalEngine.senderKey('~Omar  Z', '+966500000001'), 'omar z');
    expect(LocalEngine.senderKey('Unknown', ''), '');

    SharedPreferences.setMockInitialValues({});
    final engine = LocalEngine();
    final promo = await engine.ingestMessage(
      channel: 'email',
      senderName: 'Promo <promo@spam.com>',
      senderAddress: 'promo@spam.com',
      subject: 'Sale',
      body: 'buy now',
    );
    final omar = await engine.ingestMessage(
      channel: 'sms',
      senderName: 'Omar',
      senderAddress: '+966500000001',
      subject: '',
      body: 'hello there',
    );
    await engine.bulkMessages([promo.id, omar.id], 'done');
    expect((await engine.fetchMessages()).every((m) => m.status == 'done'), isTrue);

    final archived = await engine.ignoreSenders([(name: 'Promo <promo@spam.com>', address: 'promo@spam.com')]);
    expect(archived, 1);
    final again = await engine.ingestMessage(
      channel: 'email',
      senderName: 'Promo <promo@spam.com>',
      senderAddress: 'promo@spam.com',
      subject: 'More',
      body: 'another offer',
    );
    expect(again.id, 0);
    expect((await engine.fetchMessages()).length, 2);

    await engine.removeIgnoredSender('promo@spam.com');
    expect(await engine.fetchIgnoredSenders(), isEmpty);
    await engine.bulkMessages([promo.id], 'delete');
    expect((await engine.fetchMessages()).length, 1);
  });
}
