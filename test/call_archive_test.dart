import 'package:flutter_test/flutter_test.dart';
import 'package:personaa/models/call_archive_models.dart';

void main() {
  test('CallArchiveRecord parses a finished call with suggestions', () {
    final r = CallArchiveRecord.fromJson({
      'id': 'c1',
      'source': 'phone_recording',
      'started_at': '2026-12-12T10:00:00',
      'duration_s': 95,
      'caller_name': 'Sara',
      'status': 'done',
      'language': 'ar',
      'mixed': true,
      'text': 'مرحبا',
      'summary': {'en': 'Meeting set', 'ar': 'تم تحديد اجتماع'},
      'key_points': ['one', 'two'],
      'suggestions': [
        {'id': 's1', 'type': 'appointment', 'title': 'Meet Sara', 'status': 'new'},
      ],
      'translations': {'en': 'Hello'},
      'translating': ['en'],
    });
    expect(r.head.who, 'Sara');
    expect(r.head.busy, isFalse);
    expect(r.summaryAr, 'تم تحديد اجتماع');
    expect(r.keyPoints.length, 2);
    expect(r.suggestions.single.id, 's1');
    expect(r.translations['en'], 'Hello');
    expect(r.mixed, isTrue);
  });

  test('CallArchiveItem knows when it is still busy', () {
    final it = CallArchiveItem.fromJson({'id': 'x', 'status': 'transcribing'});
    expect(it.busy, isTrue);
    expect(it.who, '');
  });

  test('RecordingNameParser reads names and numbers from recorder file names', () {
    final a = RecordingNameParser.parse('Call recording Sara_241212_101010.m4a');
    expect(a.name, 'Sara');
    final b = RecordingNameParser.parse('Sara(+966500000001)_20241212101010.mp3');
    expect(b.name, 'Sara');
    expect(b.number, '+966500000001');
    final c = RecordingNameParser.parse('Call_+966500000001_20241212_101010.m4a');
    expect(c.name, '');
    expect(c.number, '+966500000001');
  });
}
