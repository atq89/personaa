import 'package:flutter_test/flutter_test.dart';
import 'package:personaa/main.dart';

void main() {
  testWidgets('App builds without crashing', (WidgetTester tester) async {
    await tester.pumpWidget(const PersonalAssistantApp());
    expect(find.byType(PersonalAssistantApp), findsOneWidget);
  });
}
