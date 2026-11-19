/// Age-band configuration driving input mode, word count guidance,
/// helper style, and reading support across all 3 target groups.
enum AgeBand {
  ages5to7('5-7', 'Ages 5–7'),
  ages8to10('8-10', 'Ages 8–10'),
  ages11to13('11-13', 'Ages 11–13');

  const AgeBand(this.code, this.label);
  final String code;
  final String label;

  static AgeBand fromCode(String code) => AgeBand.values.firstWhere(
    (b) => b.code == code,
    orElse: () => AgeBand.ages8to10,
  );
}

enum PrimaryInputMode { voiceFirst, voiceAndType, typeFirst }

enum HelperStyle { pictureChoices, openQuestions, craftTips }

class AgeBandConfig {
  const AgeBandConfig({
    required this.band,
    required this.primaryInput,
    required this.minWordsPerPage,
    required this.maxWordsPerPage,
    required this.targetPagesPerBook,
    required this.helperStyle,
    required this.readAloudDefault,
    required this.parentCoPilotRecommended,
  });

  final AgeBand band;
  final PrimaryInputMode primaryInput;
  final int minWordsPerPage;
  final int maxWordsPerPage;
  final int targetPagesPerBook;
  final HelperStyle helperStyle;
  final bool readAloudDefault;
  final bool parentCoPilotRecommended;

  static const Map<AgeBand, AgeBandConfig> _configs = {
    AgeBand.ages5to7: AgeBandConfig(
      band: AgeBand.ages5to7,
      primaryInput: PrimaryInputMode.voiceFirst,
      minWordsPerPage: 10,
      maxWordsPerPage: 30,
      targetPagesPerBook: 8,
      helperStyle: HelperStyle.pictureChoices,
      readAloudDefault: true,
      parentCoPilotRecommended: true,
    ),
    AgeBand.ages8to10: AgeBandConfig(
      band: AgeBand.ages8to10,
      primaryInput: PrimaryInputMode.voiceAndType,
      minWordsPerPage: 30,
      maxWordsPerPage: 80,
      targetPagesPerBook: 12,
      helperStyle: HelperStyle.openQuestions,
      readAloudDefault: false,
      parentCoPilotRecommended: false,
    ),
    AgeBand.ages11to13: AgeBandConfig(
      band: AgeBand.ages11to13,
      primaryInput: PrimaryInputMode.typeFirst,
      minWordsPerPage: 80,
      maxWordsPerPage: 200,
      targetPagesPerBook: 16,
      helperStyle: HelperStyle.craftTips,
      readAloudDefault: false,
      parentCoPilotRecommended: false,
    ),
  };

  static AgeBandConfig forBand(AgeBand band) => _configs[band]!;
}
