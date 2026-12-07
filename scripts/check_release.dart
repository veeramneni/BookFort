// Runs before Flutter compilation in Gradle and Xcode. Never print define values.
import 'dart:convert';
import 'dart:io';

List<String> releaseErrors(String encoded) {
  final values = <String, String>{};
  for (final entry in encoded.split(',')) {
    if (entry.isEmpty) continue;
    final String pair;
    try {
      pair = utf8.decode(base64.decode(entry));
    } on FormatException {
      return ['Malformed Flutter dart-defines'];
    }
    final separator = pair.indexOf('=');
    if (separator <= 0) return ['Malformed Flutter dart-defines'];
    final key = pair.substring(0, separator);
    final value = pair.substring(separator + 1);
    if (values.containsKey(key) && values[key] != value) {
      return ['Conflicting Flutter dart-defines'];
    }
    values[key] = value;
  }

  final url = Uri.tryParse(values['SUPABASE_URL'] ?? '');
  return [
    if (url == null || url.scheme != 'https' || url.host.isEmpty)
      'Missing or invalid SUPABASE_URL (expected HTTPS)',
    if ((values['SUPABASE_PUBLISHABLE_KEY'] ?? '').trim().isEmpty)
      'Missing SUPABASE_PUBLISHABLE_KEY',
    if (values['BYPASS_AUTH'] == 'true') 'BYPASS_AUTH must be off',
    if (values['PARENTAL_GATES'] == 'false') 'PARENTAL_GATES must be on',
  ];
}

void main() {
  final errors = releaseErrors(Platform.environment['DART_DEFINES'] ?? '');
  if (errors.isEmpty) return;
  stderr.writeln(
    'error: BookFort release blocked. ${errors.join('. ')}. '
    'Build with scripts/flutter_local.sh build or --dart-define-from-file=.env',
  );
  exitCode = 1;
}
