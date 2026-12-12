/// Precise daily brief built from the stored data with fixed rules (no AI).
/// Mirrors backend/agent_brief.py: every time, count and name comes straight from the data,
/// ordered by what needs the owner first. Returns one text for reading and one for speaking.
class BriefResult {
  const BriefResult(this.text, this.speech, this.counts);
  final String text;
  final String speech;
  final Map<String, int> counts;
}

class BriefBuilder {
  static const _wdAr = ['الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد'];
  static const _wdEn = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  static const _monEn = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'
  ];
  static const _goalRank = {'critical': 0, 'serious': 1, 'good_to_do': 2, 'fun': 3};

  static DateTime? _parse(dynamic v) => DateTime.tryParse((v ?? '').toString());
  static String _hm(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  static String _clip(dynamic v, [int n = 90]) {
    final t = (v ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length <= n ? t : '${t.substring(0, n - 1).trimRight()}…';
  }

  static String _dur(int mins, bool ar) {
    mins = mins < 0 ? 0 : mins;
    final h = mins ~/ 60, m = mins % 60;
    if (ar) {
      if (h > 0 && m > 0) return '$h ساعة و$m دقيقة';
      if (h > 0) return '$h ساعة';
      return '$m دقيقة';
    }
    if (h > 0 && m > 0) return '$h h $m min';
    if (h > 0) return '$h h';
    return '$m min';
  }

  static String _in(int mins, bool ar) =>
      mins <= 0 ? (ar ? 'الآن' : 'now') : (ar ? 'خلال ${_dur(mins, true)}' : 'in ${_dur(mins, false)}');

  static String _ago(int mins, bool ar) =>
      mins < 2 ? (ar ? 'الآن' : 'just now') : (ar ? 'منذ ${_dur(mins, true)}' : '${_dur(mins, false)} ago');

  static DateTime _at(DateTime day, String hhmm, String fallback) {
    final m = RegExp(r'^\s*(\d{1,2}):(\d{2})').firstMatch(hhmm.isEmpty ? fallback : hhmm) ??
        RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(fallback)!;
    return DateTime(day.year, day.month, day.day, int.parse(m.group(1)!) % 24, int.parse(m.group(2)!));
  }

  /// Longest free stretch (>= 45 min) between now and bedtime, or null.
  static (DateTime, DateTime)? _freeWindow(
    Map<String, dynamic> profile,
    DateTime now,
    List<(DateTime, DateTime, Map<String, dynamic>)> appts,
  ) {
    final day = DateTime(now.year, now.month, now.day);
    final wake = _at(day, (profile['sleep_end'] ?? '07:00').toString(), '07:00');
    var sleep = _at(day, (profile['sleep_start'] ?? '23:00').toString(), '23:00');
    if (!sleep.isAfter(wake)) sleep = sleep.add(const Duration(days: 1));
    var cursor = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    (DateTime, DateTime)? best;
    final sorted = [...appts]..sort((a, b) => a.$1.compareTo(b.$1));
    for (final a in sorted) {
      if (!a.$2.isAfter(cursor)) continue;
      if (a.$1.isAfter(sleep)) break;
      if (a.$1.isAfter(cursor) && (best == null || a.$1.difference(cursor) > best.$2.difference(best.$1))) {
        best = (cursor, a.$1);
      }
      if (a.$2.isAfter(cursor)) cursor = a.$2;
    }
    if (cursor.isBefore(sleep) && (best == null || sleep.difference(cursor) > best.$2.difference(best.$1))) {
      best = (cursor, sleep);
    }
    if (best != null && best.$2.difference(best.$1) >= const Duration(minutes: 45)) return best;
    return null;
  }

  /// "Next prayer: Asr 15:20 (in 1 h 10 min)" from aladhan-style timings, or ''.
  static String nextPrayerLine(Map<String, dynamic> times, DateTime now, bool ar) {
    const names = [
      ['Fajr', 'الفجر'], ['Dhuhr', 'الظهر'], ['Asr', 'العصر'], ['Maghrib', 'المغرب'], ['Isha', 'العشاء']
    ];
    DateTime? bestT;
    List<String>? bestN;
    for (final n in names) {
      final m = RegExp(r'^\s*(\d{1,2}):(\d{2})').firstMatch((times[n[0]] ?? '').toString());
      if (m == null) continue;
      final t = DateTime(now.year, now.month, now.day, int.parse(m.group(1)!), int.parse(m.group(2)!));
      if (t.isAfter(now) && (bestT == null || t.isBefore(bestT))) {
        bestT = t;
        bestN = n;
      }
    }
    if (bestT == null || bestN == null) return '';
    final mins = bestT.difference(now).inMinutes;
    return ar
        ? 'الصلاة القادمة: ${bestN[1]} ${_hm(bestT)} (${_in(mins, true)})'
        : 'Next prayer: ${bestN[0]} ${_hm(bestT)} (${_in(mins, false)})';
  }

  static BriefResult build({
    required Map<String, dynamic> profile,
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> appointments,
    required List<Map<String, dynamic>> reminders,
    required List<Map<String, dynamic>> goals,
    required List<Map<String, dynamic>> calls,
    required DateTime now,
    required bool ar,
    String weatherLine = '',
    String prayerLine = '',
    int maxItems = 3,
  }) {
    now = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    final owner = (profile['name'] ?? '').toString().trim();
    final first = owner.isNotEmpty && owner.toLowerCase() != 'user' ? owner.split(RegExp(r'\s+')).first : '';
    final lines = <String>[];
    final speech = <String>[];
    void say(String written, [String? spoken]) {
      lines.add(written);
      speech.add(spoken ?? written);
    }

    final hour = now.hour;
    final wd = now.weekday - 1;
    final head = ar
        ? '${hour < 12 ? 'صباح الخير' : hour < 18 ? 'مساء الخير' : 'مساء النور'}${first.isEmpty ? '' : ' $first'}، اليوم ${_wdAr[wd]} ${now.day}/${now.month} والساعة ${_hm(now)}.'
        : '${hour < 12 ? 'Good morning' : hour < 18 ? 'Good afternoon' : 'Good evening'}${first.isEmpty ? '' : ' $first'}. It is ${_wdEn[wd]} ${now.day} ${_monEn[now.month - 1]}, ${_hm(now)}.';

    // ---- messages
    final byPrio = <String, List<Map<String, dynamic>>>{
      'critical': [], 'action_needed': [], 'attention': [], 'not_important': []
    };
    for (final m in messages) {
      if (m['status'] != 'unread') continue;
      final p = (m['priority'] ?? 'attention').toString();
      (byPrio[p] ??= []).add(m);
    }
    for (final l in byPrio.values) {
      l.sort((a, b) => (b['received_at'] ?? '').toString().compareTo((a['received_at'] ?? '').toString()));
    }
    final crit = byPrio['critical']!, act = byPrio['action_needed']!, att = byPrio['attention']!;
    final low = byPrio['not_important']!.length;

    (String, String) msgLine(Map<String, dynamic> m) {
      final who = _clip((m['sender_name'] ?? '').toString().replaceAll(RegExp(r'<[^>]+>'), '').trim().isEmpty
          ? '?'
          : (m['sender_name'] ?? '').toString().replaceAll(RegExp(r'<[^>]+>'), '').trim(), 30);
      final what = _clip(
          (m['needs_summary'] ?? '').toString().isNotEmpty
              ? m['needs_summary']
              : ((m['subject'] ?? '').toString().isNotEmpty ? m['subject'] : m['body']),
          80);
      final rec = _parse(m['received_at']);
      final age = rec != null && !rec.isAfter(now) ? _ago(now.difference(rec).inMinutes, ar) : '';
      return ('$who: $what${age.isEmpty ? '' : ' ($age)'}', '$who: $what');
    }

    String more(int n) => ar ? '  - و$n أخرى' : '  - +$n more';
    final urgent = <String>[];
    if (crit.isNotEmpty) {
      urgent.add('${ar ? 'حرج' : 'CRITICAL'} (${crit.length})');
      for (final m in crit.take(maxItems)) {
        urgent.add('  - ${msgLine(m).$1}');
      }
      if (crit.length > maxItems) urgent.add(more(crit.length - maxItems));
    }
    if (act.isNotEmpty) {
      urgent.add('${ar ? 'يحتاج إجراء' : 'NEEDS ACTION'} (${act.length})');
      for (final m in act.take(maxItems)) {
        urgent.add('  - ${msgLine(m).$1}');
      }
      if (act.length > maxItems) urgent.add(more(act.length - maxItems));
    }

    // ---- appointments
    final appts = <(DateTime, DateTime, Map<String, dynamic>)>[];
    for (final a in appointments) {
      final s = _parse(a['start_iso']), e = _parse(a['end_iso']);
      if (s != null && e != null && e.isAfter(now)) appts.add((s, e, a));
    }
    appts.sort((a, b) => a.$1.compareTo(b.$1));
    final todayEnd = DateTime(now.year, now.month, now.day, 23, 59);
    final tomorrow = now.add(const Duration(days: 1));
    bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
    final ongoing = appts.where((x) => !x.$1.isAfter(now) && now.isBefore(x.$2)).toList();
    final todays = appts.where((x) => x.$1.isAfter(now) && !x.$1.isAfter(todayEnd)).toList();
    final tomorrowList = appts.where((x) => sameDay(x.$1, tomorrow)).toList();

    String apptText((DateTime, DateTime, Map<String, dynamic>) x) {
      final who = (x.$3['with_person'] ?? '').toString().trim();
      final withs = who.isEmpty ? '' : '${ar ? ' مع ' : ' with '}${_clip(who, 30)}';
      return '${_hm(x.$1)}–${_hm(x.$2)} ${_clip(x.$3['title'], 50)}$withs';
    }

    final conflicts = <String>[];
    for (var i = 0; i < appts.length - 1; i++) {
      if (appts[i + 1].$1.isBefore(appts[i].$2) && !appts[i].$1.isAfter(DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 23, 59))) {
        final a = _clip(appts[i].$3['title'], 30), b = _clip(appts[i + 1].$3['title'], 30);
        conflicts.add(ar
            ? 'تعارض: $a و$b الساعة ${_hm(appts[i + 1].$1)}'
            : 'Conflict: $a overlaps $b at ${_hm(appts[i + 1].$1)}');
      }
    }

    // ---- reminders still to come today
    final rems = <(DateTime, Map<String, dynamic>)>[];
    for (final r in reminders) {
      final m = RegExp(r'^\s*(\d{1,2}):(\d{2})').firstMatch((r['time_hhmm'] ?? '').toString());
      if (m == null) continue;
      final t = DateTime(now.year, now.month, now.day, int.parse(m.group(1)!) % 24, int.parse(m.group(2)!));
      if (t.isAfter(now)) rems.add((t, r));
    }
    rems.sort((a, b) => a.$1.compareTo(b.$1));

    // ---- goals needing attention
    final active = goals.where((g) => (g['status'] ?? 'active').toString() != 'completed').toList()
      ..sort((a, b) => (_goalRank[a['priority']] ?? 2).compareTo(_goalRank[b['priority']] ?? 2));
    final dueGoals = <(String, String)>[];
    for (final g in active) {
      final td = (g['target_date'] ?? '').toString().isEmpty ? null : _parse(g['target_date']);
      final prog = (g['progress_pct'] as num?)?.toInt() ?? 0;
      final title = _clip(g['title'], 50);
      var flag = '';
      if (td != null) {
        final days = DateTime(td.year, td.month, td.day).difference(DateTime(now.year, now.month, now.day)).inDays;
        if (days < 0 && prog < 100) {
          flag = ar ? 'متأخر ${-days} يوم، التقدم $prog%' : 'overdue by ${-days} d, $prog% done';
        } else if (days <= 7 && prog < 100) {
          flag = ar ? 'باقي $days يوم، التقدم $prog%' : 'due in $days d, $prog% done';
        }
      }
      if (flag.isEmpty && (g['priority'] == 'critical' || g['priority'] == 'serious') && prog < 50) {
        flag = ar ? 'التقدم $prog% فقط' : 'only $prog% done';
      }
      if (flag.isNotEmpty) dueGoals.add((title, flag));
    }

    // ---- calls (24 h)
    final since = now.subtract(const Duration(hours: 24));
    final recentCalls = calls.where((c) {
      final t = _parse(c['started_at']);
      return t != null && !t.isBefore(since);
    }).toList();
    final booked = recentCalls.where((c) => c['appointment_id'] != null).length;

    // ================= assemble =================
    lines.add(head);
    speech.add(head);
    if (urgent.isNotEmpty) {
      lines.add(ar ? '⚠ يحتاج انتباهك الآن:' : '⚠ Needs you now:');
      lines.addAll(urgent);
      final sp = <String>[];
      if (crit.isNotEmpty) {
        final items = crit.take(maxItems).map((m) => msgLine(m).$2).join(ar ? '؛ ' : '; ');
        sp.add(ar ? 'لديك ${crit.length} رسالة حرجة: $items.' : '${crit.length} critical: $items.');
      }
      if (act.isNotEmpty) {
        final items = act.take(maxItems).map((m) => msgLine(m).$2).join(ar ? '؛ ' : '; ');
        sp.add(ar ? 'و${act.length} تحتاج إجراء: $items.' : '${act.length} need action: $items.');
      }
      speech.add(sp.join(' '));
    } else {
      say(ar ? 'لا توجد رسائل حرجة أو تحتاج إجراء.' : 'No critical messages and nothing needs action.');
    }
    if (att.isNotEmpty) {
      lines.add(ar ? '• للعلم (${att.length}):' : '• For your information (${att.length}):');
      for (final m in att.take(maxItems)) {
        lines.add('  - ${msgLine(m).$1}');
      }
      if (att.length > maxItems) lines.add(more(att.length - maxItems));
      if (urgent.isEmpty) {
        final items = att.take(2).map((m) => msgLine(m).$2).join(ar ? '؛ ' : '; ');
        speech.add(ar ? 'لديك ${att.length} رسالة للعلم: $items.' : '${att.length} for your information: $items.');
      }
    }
    if (low > 0) {
      lines.add(ar ? '• $low منخفضة الأهمية (إعلانات وإشعارات)' : '• $low low-priority (promos and notifications)');
    }

    if (ongoing.isNotEmpty) {
      final x = ongoing.first;
      final left = x.$2.difference(now).inMinutes;
      say(
        ar ? 'الآن: ${apptText(x)} (ينتهي ${_in(left, true)})' : 'Now: ${apptText(x)} (ends ${_in(left, false)})',
        ar
            ? 'أنت الآن في ${_clip(x.$3['title'], 40)}، وينتهي ${_in(left, true)}.'
            : 'You are in ${_clip(x.$3['title'], 40)}, ending ${_in(left, false)}.',
      );
    }
    if (todays.isNotEmpty) {
      final nxt = todays.first;
      final mins = nxt.$1.difference(now).inMinutes;
      lines.add(ar ? '📅 مواعيد اليوم:' : '📅 Today:');
      for (final x in todays.take(4)) {
        lines.add('  - ${apptText(x)}');
      }
      if (todays.length > 4) lines.add(ar ? '  - و${todays.length - 4} أخرى' : '  - +${todays.length - 4}');
      final who = (nxt.$3['with_person'] ?? '').toString().trim();
      final title = _clip(nxt.$3['title'], 40);
      speech.add(ar
          ? 'أقرب موعد: $title${who.isEmpty ? '' : ' مع $who'} الساعة ${_hm(nxt.$1)}، ${_in(mins, true)}.${todays.length > 1 ? ' وبعده ${todays.length - 1} موعد.' : ''}'
          : 'Next appointment: $title${who.isEmpty ? '' : ' with $who'} at ${_hm(nxt.$1)}, ${_in(mins, false)}.${todays.length > 1 ? ' ${todays.length - 1} more after that.' : ''}');
    } else if (ongoing.isEmpty) {
      say(ar ? 'لا مواعيد متبقية اليوم.' : 'No appointments left today.');
    }
    for (final c in conflicts.take(2)) {
      say('⚠ $c');
    }
    final win = _freeWindow(profile, now, appts);
    if (win != null && (todays.isNotEmpty || ongoing.isNotEmpty)) {
      final span = win.$2.difference(win.$1).inMinutes;
      say(
        ar
            ? 'أطول وقت فاضي: ${_hm(win.$1)}–${_hm(win.$2)} (${_dur(span, true)})'
            : 'Longest free window: ${_hm(win.$1)}–${_hm(win.$2)} (${_dur(span, false)})',
        ar
            ? 'أطول وقت فاضي اليوم من ${_hm(win.$1)} إلى ${_hm(win.$2)}.'
            : 'Your longest free window today is ${_hm(win.$1)} to ${_hm(win.$2)}.',
      );
    }
    if (tomorrowList.isNotEmpty && (hour >= 16 || todays.isEmpty)) {
      final f = tomorrowList.first;
      say(ar
          ? 'غداً: ${tomorrowList.length} موعد، أولها ${_hm(f.$1)} ${_clip(f.$3['title'], 40)}'
          : 'Tomorrow: ${tomorrowList.length} appointment(s), first at ${_hm(f.$1)} ${_clip(f.$3['title'], 40)}');
    }

    if (rems.isNotEmpty) {
      lines.add(ar ? '⏰ تذكيرات قادمة:' : '⏰ Reminders coming up:');
      for (final r in rems.take(maxItems)) {
        lines.add('  - ${_hm(r.$1)} ${_clip(r.$2['title'], 60)}');
      }
      final r0 = rems.first;
      final extra = rems.length > 1 ? (ar ? ' و${rems.length - 1} تذكير آخر اليوم.' : ' ${rems.length - 1} more today.') : '';
      speech.add((ar
              ? 'أقرب تذكير: ${_clip(r0.$2['title'], 50)} الساعة ${_hm(r0.$1)}.'
              : 'Next reminder: ${_clip(r0.$2['title'], 50)} at ${_hm(r0.$1)}.') +
          extra);
    }

    if (dueGoals.isNotEmpty) {
      lines.add(ar ? '🎯 أهداف تحتاج متابعة:' : '🎯 Goals to push:');
      for (final g in dueGoals.take(maxItems)) {
        lines.add('  - ${g.$1} — ${g.$2}');
      }
      final two = dueGoals.take(2).map((g) => '${g.$1} (${g.$2})').join(ar ? '؛ ' : '; ');
      speech.add(ar ? 'أهدافك: $two.' : 'Goals: $two.');
    }

    if (recentCalls.isNotEmpty) {
      say(
        ar
            ? 'مكالمات آخر 24 ساعة: ${recentCalls.length}${booked > 0 ? '، حُجز منها $booked موعد' : ''}'
            : 'Calls in the last 24 h: ${recentCalls.length}${booked > 0 ? ', $booked booked an appointment' : ''}',
        '',
      );
    }
    if (weatherLine.isNotEmpty) say(weatherLine);
    if (prayerLine.isNotEmpty) say(prayerLine);

    String step;
    if (crit.isNotEmpty) {
      step = ar ? 'ابدأ بـ ${msgLine(crit.first).$2}' : 'Start with ${msgLine(crit.first).$2}';
    } else if (todays.isNotEmpty && todays.first.$1.difference(now) <= const Duration(minutes: 60)) {
      final t = _clip(todays.first.$3['title'], 40);
      step = ar ? 'استعد لموعد $t الساعة ${_hm(todays.first.$1)}' : 'Get ready for $t at ${_hm(todays.first.$1)}';
    } else if (act.isNotEmpty) {
      step = ar ? 'ردّ على ${msgLine(act.first).$2}' : 'Reply to ${msgLine(act.first).$2}';
    } else if (dueGoals.isNotEmpty) {
      step = ar ? 'خصص وقتاً لهدف ${dueGoals.first.$1}' : 'Make time for the goal: ${dueGoals.first.$1}';
    } else {
      step = ar ? 'لا شيء عاجل الآن.' : 'Nothing urgent right now.';
    }
    lines.add('${ar ? '▶ الخطوة التالية: ' : '▶ Next step: '}$step');
    speech.add('${ar ? 'الخطوة التالية: ' : 'Next step: '}${step.endsWith('.') ? step.substring(0, step.length - 1) : step}.');

    final parts = <String>[];
    for (final s in speech) {
      final t = s.replaceAll(RegExp('[•▶⚠📅⏰🎯]'), '').trim();
      if (t.isEmpty) continue;
      parts.add('.!?؟…'.contains(t[t.length - 1]) ? t : '$t.');
    }
    return BriefResult(lines.join('\n'), parts.join(' '), {
      'critical': crit.length,
      'action_needed': act.length,
      'attention': att.length,
      'low': low,
      'appointments_today': todays.length + ongoing.length,
      'conflicts': conflicts.length,
      'reminders_today': rems.length,
      'goals_attention': dueGoals.length,
      'calls_24h': recentCalls.length,
    });
  }
}
