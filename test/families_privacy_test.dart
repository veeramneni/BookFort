import 'package:bookfort/core/pii_tokenizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Report text removes common contact formats before upload', () {
    expect(
      PiiTokenizer.redactContacts(
        'Write to a@example.org at 42 Pine Street or call +1 (555) 123-4567.',
      ),
      'Write to [email] at [address] or call [phone].',
    );
    expect(PiiTokenizer.redactContacts('5551234567'), '[phone]');
    expect(PiiTokenizer.redactContacts('Page 12 is scary'), 'Page 12 is scary');
  });
}
