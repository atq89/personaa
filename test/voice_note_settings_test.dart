import 'package:flutter_test/flutter_test.dart';
import 'package:personaa/models/call_archive_models.dart';

void main() {
  test('voice notes setting defaults on and follows the server', () {
    expect(CallArchiveSettings.fromJson({'settings': {}}).voiceNotes, true);
    expect(CallArchiveSettings.fromJson({'settings': {'voice_notes': false}}).voiceNotes, false);
  });
}
