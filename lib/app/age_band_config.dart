/// Legacy age-band enum kept for backward compatibility with existing
/// database rows (`children.age_band`, `books.age_band`). The studio now offers
/// one flexible experience for all young authors with consistent safety rules.
enum AgeBand {
  ages5to7('5-7', 'Ages 5–7'),
  ages8to10('8-10', 'Ages 8–10'),
  ages11to13('11-13', 'Ages 11–13');

  const AgeBand(this.code, this.label);
  final String code;
  final String label;

  static const AgeBand defaultBand = AgeBand.ages8to10;

  static AgeBand fromCode(String code) => AgeBand.values.firstWhere(
    (b) => b.code == code,
    orElse: () => defaultBand,
  );
}

/// Generous page cap per book so kids can write a quick 2-page picture book
/// or a longer multi-chapter adventure.
const int kMaxMainPagesPerBook = 16;
