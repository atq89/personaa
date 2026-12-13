import 'package:flutter_test/flutter_test.dart';
import 'package:personaa/models/assistant_models.dart';

void main() {
  Map<String, dynamic> row(Map<String, dynamic> extra) => {
        'id': 1,
        'channel': 'whatsapp',
        'sender_name': 'Sara',
        'body': 'hi',
        'status': 'unread',
        ...extra,
      };

  test('actionOwner follows the server value', () {
    expect(AssistantMessage.fromJson(row({'action_owner': 'them', 'action_required': 0})).actionOwner, 'them');
    expect(AssistantMessage.fromJson(row({'action_owner': 'me', 'action_required': 1})).actionOwner, 'me');
  });

  test('older messages without action_owner fall back to action_required', () {
    expect(AssistantMessage.fromJson(row({'action_required': 1})).actionOwner, 'me');
    expect(AssistantMessage.fromJson(row({'action_required': 0})).actionOwner, 'none');
  });
}
