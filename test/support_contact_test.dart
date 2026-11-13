import 'package:flutter_test/flutter_test.dart';
import 'package:cave_restaurants/core/services/support_contact.dart';

void main() {
  test('WhatsApp and email links for the payment help card', () {
    final c = SupportContact.fromMap({'whatsapp': '+961 81 804 403'});
    expect(c.whatsappUri('Hi')!.toString(), 'https://wa.me/96181804403?text=Hi');
    expect(c.phone, '+961 81 804 403');
    expect(
      c.mailtoUri(subject: 'Pay now', body: 'a b').toString(),
      'mailto:info@cave.technology?subject=Pay%20now&body=a%20b',
    );
    expect(SupportContact.defaults.whatsappUri(), isNull);
  });
}
