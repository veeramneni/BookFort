/// Scrubs child nicknames into placeholder tokens (`{{AUTHOR_1}}`) before
/// any prompt leaves for Vertex AI, and checks kid-entered text for accidental
/// personal information (phone numbers, email addresses, street addresses).
class PiiTokenizer {
  PiiTokenizer(List<String> authorNicknames)
    : _nicknameToToken = {
        for (var i = 0; i < authorNicknames.length; i++)
          if (authorNicknames[i].trim().isNotEmpty)
            authorNicknames[i].trim(): '{{AUTHOR_${i + 1}}}',
      };

  final Map<String, String> _nicknameToToken;

  /// Replaces any occurrence of author nicknames (case-insensitive, whole word)
  /// with `{{AUTHOR_1}}`, `{{AUTHOR_2}}`, etc.
  String scrubNicknames(String input) {
    var result = input;
    for (final entry in _nicknameToToken.entries) {
      final pattern = RegExp(
        r'\b' + RegExp.escape(entry.key) + r'\b',
        caseSensitive: false,
      );
      result = result.replaceAll(pattern, entry.value);
    }
    return result;
  }

  /// Restores placeholder tokens back to nicknames for local UI display.
  String restoreNicknames(String input) {
    var result = input;
    for (final entry in _nicknameToToken.entries) {
      result = result.replaceAll(entry.value, entry.key);
    }
    return result;
  }

  static final RegExp _emailRegex = RegExp(
    r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b',
  );
  static final RegExp _phoneRegex = RegExp(
    r'\b(?:\+?1[-.\s]?)?(?:\(\d{3}\)|\d{3})[-.\s]\d{3}[-.\s]\d{4}\b',
  );
  static final RegExp _streetAddressRegex = RegExp(
    r'\b\d{1,5}\s+[A-Za-z0-9.\s]{2,25}\s+(?:Street|St|Avenue|Ave|Road|Rd|Boulevard|Blvd|Lane|Ln|Drive|Dr|Court|Ct)\b',
    caseSensitive: false,
  );

  /// Best-effort contact redaction for safety reports, including pasted text.
  static String redactContacts(String text) => text
      .replaceAll(_emailRegex, '[email]')
      .replaceAll(_streetAddressRegex, '[address]')
      .replaceAll(RegExp(r'\+?\d(?:[\s().-]*\d){6,14}\b'), '[phone]');

  /// Returns a list of kid-friendly warnings if text appears to contain PII.
  static List<String> detectPersonalInfo(String text) {
    final findings = <String>[];
    if (_emailRegex.hasMatch(text)) {
      findings.add('email_address');
    }
    if (_phoneRegex.hasMatch(text)) {
      findings.add('phone_number');
    }
    if (_streetAddressRegex.hasMatch(text)) {
      findings.add('street_address');
    }
    return findings;
  }
}
