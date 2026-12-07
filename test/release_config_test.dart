import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../scripts/check_release.dart';

String encode(List<String> pairs) =>
    pairs.map((pair) => base64.encode(utf8.encode(pair))).join(',');

void main() {
  const url = 'SUPABASE_URL=https://test.supabase.co';
  const key = 'SUPABASE_PUBLISHABLE_KEY=test==';

  test('release accepts complete Flutter defines including padded values', () {
    expect(releaseErrors(encode([url, key, 'EXTRA=你好,world'])), isEmpty);
    expect(
      releaseErrors(
        encode([url, key, 'BYPASS_AUTH=false', 'PARENTAL_GATES=true']),
      ),
      isEmpty,
    );
  });

  test('release rejects missing, invalid or conflicting Supabase values', () {
    for (final pairs in <List<String>>[
      [],
      [url],
      [key],
      [url, 'SUPABASE_PUBLISHABLE_KEY=   '],
      ['SUPABASE_URL=bogus', key],
      ['SUPABASE_URL=http://example.org', key],
      [url, key, 'SUPABASE_PUBLISHABLE_KEY=other'],
    ]) {
      final errors = releaseErrors(encode(pairs));
      expect(errors, isNotEmpty);
      expect(errors.join(), isNot(contains('test==')));
    }
  });

  test('release rejects demo flags and malformed Flutter arguments', () {
    for (final flag in [
      'BYPASS_AUTH=true',
      'PARENTAL_GATES=false',
      'invalid',
    ]) {
      expect(releaseErrors(encode([url, key, flag])), isNotEmpty);
    }
    expect(releaseErrors('${encode([url, key])},???'), isNotEmpty);
  });
}
