enum ConsentStatus {
  pending('pending'),
  verified('verified'),
  revoked('revoked');

  const ConsentStatus(this.value);
  final String value;

  static ConsentStatus fromValue(String value) => ConsentStatus.values
      .firstWhere((s) => s.value == value, orElse: () => ConsentStatus.pending);
}

class ParentProfile {
  const ParentProfile({
    required this.id,
    required this.displayName,
    required this.consentStatus,
  });

  final String id;
  final String displayName;
  final ConsentStatus consentStatus;

  bool get hasVerifiedConsent => consentStatus == ConsentStatus.verified;

  factory ParentProfile.fromJson(Map<String, dynamic> json) => ParentProfile(
    id: json['id'] as String,
    displayName: json['display_name'] as String? ?? 'Parent',
    consentStatus: ConsentStatus.fromValue(
      json['consent_status'] as String? ?? 'pending',
    ),
  );
}
