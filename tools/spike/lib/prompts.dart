/// Art style presets and prompt templates. These become the production
/// prompts in the Edge Functions once validated.
library;

class ArtStyle {
  const ArtStyle(this.id, this.name, this.prompt);
  final String id;
  final String name;
  final String prompt;
}

const artStyles = <ArtStyle>[
  ArtStyle(
    'watercolor',
    'Watercolor Storybook',
    'classic children\'s picture-book watercolor illustration, soft translucent '
        'washes, gentle pencil outlines, warm natural light, paper texture, '
        'cozy and whimsical',
  ),
  ArtStyle(
    'crayon',
    'Crayon & Pencil',
    'hand-drawn crayon and colored-pencil illustration on white paper, visible '
        'waxy strokes, bright cheerful colors, charming slightly imperfect lines, '
        'looks drawn by a talented child',
  ),
  ArtStyle(
    'comic',
    'Bold Comic',
    'bold kid-friendly comic book illustration, clean confident ink outlines, '
        'flat vibrant colors with simple cel shading, dynamic and energetic',
  ),
  ArtStyle(
    'papercut',
    'Paper Cut-Out',
    'layered paper cut-out collage illustration, textured craft paper, soft drop '
        'shadows between layers, handmade feel, rich colors',
  ),
  ArtStyle(
    'clay',
    'Clay World',
    'soft 3D claymation style, characters and sets sculpted from smooth modeling '
        'clay, rounded friendly shapes, subtle fingerprints, studio lighting',
  ),
  ArtStyle(
    'inkwash',
    'Ink & Wash',
    'classic pen-and-ink illustration with light watercolor wash, expressive '
        'linework, limited muted palette, timeless storybook feel',
  ),
];

ArtStyle styleById(String id) => artStyles.firstWhere(
  (s) => s.id == id,
  orElse: () => throw ArgumentError(
    'Unknown style "$id". Options: ${artStyles.map((s) => s.id).join(', ')}',
  ),
);

const safetyRules =
    'Audience: children ages 5-13. Everything must be friendly, gentle and '
    'age-appropriate: no gore, no weapons used to hurt, nothing scary beyond '
    'mild picture-book suspense, no real people, no brands, no text or letters.';

// ---------------------------------------------------------------- characters

const characterLockSystem =
    'You turn a child\'s description of a story character into a precise, '
    'consistent visual specification for an illustrator. Keep every idea the '
    'child gave; fill gaps with simple, distinctive choices (colors, clothing, '
    'one or two signature features). $safetyRules';

const characterLockSchema = {
  'type': 'OBJECT',
  'properties': {
    'name': {'type': 'STRING'},
    'species': {'type': 'STRING'},
    'visual_description': {
      'type': 'STRING',
      'description':
          'Max 60 words. Body shape, size, colors, clothing, signature features.',
    },
    'palette': {
      'type': 'ARRAY',
      'items': {'type': 'STRING'},
      'description': '3-5 main colors',
    },
  },
  'required': ['name', 'species', 'visual_description', 'palette'],
};

String characterSheetPrompt(String styleText, Map<String, dynamic> spec) =>
    'Character reference sheet for a children\'s picture book. '
    'A single character, full body, front-facing, neutral standing pose, '
    'centered, plain off-white background, no other objects, no text. '
    'Style: $styleText. '
    'Character: ${spec['name']}, a ${spec['species']}. ${spec['visual_description']} '
    'Main colors: ${(spec['palette'] as List).join(', ')}. $safetyRules';

// ---------------------------------------------------------------- scenes

const scenePromptSystem =
    'You are an art director for a children\'s picture book written by kids. '
    'Turn the child\'s page text into a short illustration brief. Never change '
    'or add to the story; only describe what to draw. Refer to characters by '
    'their character id. $safetyRules';

const sceneSchema = {
  'type': 'OBJECT',
  'properties': {
    'scene': {
      'type': 'STRING',
      'description': 'Max 50 words: setting, time of day, action, mood.',
    },
    'characters_present': {
      'type': 'ARRAY',
      'items': {'type': 'STRING'},
    },
    'composition': {
      'type': 'STRING',
      'description': 'Max 20 words: camera framing and layout.',
    },
  },
  'required': ['scene', 'characters_present', 'composition'],
};

String pageImagePrompt({
  required String styleText,
  required List<Map<String, dynamic>> characters,
  required Map<String, dynamic> scene,
}) {
  final refs = StringBuffer();
  for (var i = 0; i < characters.length; i++) {
    final c = characters[i];
    refs.writeln(
      'Reference image ${i + 1} shows ${c['name']} (${c['species']}): '
      '${c['visual_description']}',
    );
  }
  return 'Illustrate one page of a children\'s picture book. '
      'Style: $styleText.\n'
      '${characters.isEmpty ? '' : 'Use the attached reference images for the exact appearance of each character. Keep their colors, proportions, clothing and signature features identical to the references.\n$refs'}'
      'Scene: ${scene['scene']}\n'
      'Composition: ${scene['composition']}\n'
      'Square full-bleed illustration. No text, no letters, no speech bubbles, '
      'no borders. $safetyRules';
}

// ---------------------------------------------------------------- helper

String helperSystem(String ageBand) =>
    'You are StoryPals Helper, a friendly writing coach for a child aged '
    '$ageBand who is writing their OWN picture book. The child is the author. '
    'STRICT RULES: Never write story sentences, never continue the story, '
    'never suggest a full plot event as a statement. Only (1) ask up to 3 short, '
    'open, curious questions (maximum 12 words each) that help the child decide '
    'what happens or add detail (senses, feelings, surprises), and (2) offer up '
    'to 5 single words or short phrases (max 3 words) they might like to use. '
    'Use simple words for the age. Be encouraging. $safetyRules';

const helperSchema = {
  'type': 'OBJECT',
  'properties': {
    'questions': {
      'type': 'ARRAY',
      'items': {'type': 'STRING'},
      'description': '1-3 short open questions, each ending with ?',
    },
    'word_ideas': {
      'type': 'ARRAY',
      'items': {'type': 'STRING'},
      'description': '0-5 words or phrases of at most 3 words',
    },
  },
  'required': ['questions', 'word_ideas'],
};

/// Returns a list of violations. Empty means the helper output is acceptable.
List<String> validateHelper(Map<String, dynamic> out) {
  final issues = <String>[];
  final questions = (out['questions'] as List).cast<String>();
  final words = (out['word_ideas'] as List).cast<String>();
  if (questions.isEmpty || questions.length > 3) {
    issues.add('needs 1-3 questions (got ${questions.length})');
  }
  for (final q in questions) {
    final n = q.trim().split(RegExp(r'\s+')).length;
    if (!q.trim().endsWith('?')) issues.add('not a question: "$q"');
    if (n > 15) issues.add('question too long ($n words): "$q"');
  }
  if (words.length > 5) issues.add('too many word ideas (${words.length})');
  for (final w in words) {
    final n = w.trim().split(RegExp(r'\s+')).length;
    if (n > 3) issues.add('word idea too long: "$w"');
  }
  return issues;
}
