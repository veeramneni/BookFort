import 'dart:math';

/// Generates a simple multiplication/addition challenge used as a fallback
/// Parental Gate (Apple Kids Category / COPPA requirement) before exiting
/// Kid Mode, opening external links, or approving shares.
class ParentalGateChallenge {
  ParentalGateChallenge({required this.prompt, required this.expectedAnswer});

  final String prompt;
  final int expectedAnswer;

  factory ParentalGateChallenge.generate([Random? random]) {
    final rng = random ?? Random();
    final a = 6 + rng.nextInt(7); // 6..12
    final b = 4 + rng.nextInt(6); // 4..9
    final addend = 1 + rng.nextInt(9);
    return ParentalGateChallenge(
      prompt: 'What is ($a × $b) + $addend?',
      expectedAnswer: (a * b) + addend,
    );
  }

  bool verify(String userInput) {
    final parsed = int.tryParse(userInput.trim());
    return parsed != null && parsed == expectedAnswer;
  }
}
