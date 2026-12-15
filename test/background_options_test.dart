import 'package:flutter_test/flutter_test.dart';
import 'package:personaa/services/background_bridge.dart';

void main() {
  tearDown(() {
    BgOptions.background = false;
    BgOptions.critical = true;
  });

  test('categories are always allowed in the open app', () {
    BgOptions.background = false;
    BgOptions.critical = false;
    expect(BgOptions.allow(BgOptions.critical), isTrue);
  });

  test('in the background a category follows its switch', () {
    BgOptions.background = true;
    BgOptions.critical = false;
    expect(BgOptions.allow(BgOptions.critical), isFalse);
    BgOptions.critical = true;
    expect(BgOptions.allow(BgOptions.critical), isTrue);
  });
}
