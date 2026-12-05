import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/data/models/book_models.dart';

/// A real, AI-illustrated example book (generated during the Phase 0 spike
/// with Gemini on Vertex AI) so the bookshelf never starts empty.
Book buildSampleBook({required String authorId, required String authorName}) {
  final now = DateTime.now().subtract(const Duration(days: 1));
  const id = 'sample-moon-dragon';
  return Book(
    id: id,
    title: 'The Moon Dragon',
    storyIdea: 'A shy dragon who is scared of the dark helps a lost baby star.',
    artStyleId: 'watercolor',
    ageBand: AgeBand.ages8to10,
    isSample: true,
    status: BookStatus.published,
    createdAt: now,
    updatedAt: now,
    authors: [
      BookAuthor(childId: authorId, nickname: authorName, avatarKey: 'dragon'),
    ],
    characters: [
      BookCharacter(
        id: 'pip',
        name: 'Pip',
        species: 'Little purple dragon',
        kidDescription:
            'Scared of the dark, tiny wings, yellow scarf his grandma made',
        createdByChildId: authorId,
        visualDescription:
            'Small chubby lavender dragon, stubby wings, cozy yellow knitted scarf.',
        imageRef: 'asset:assets/sample/char_pip.jpg',
        moderatedDescription:
            'Pip. Little purple dragon. Scared of the dark, tiny wings, yellow scarf his grandma made',
        status: GenStatus.ready,
      ),
      BookCharacter(
        id: 'biscuit',
        name: 'Biscuit',
        species: 'Corgi with a jetpack',
        kidDescription: 'Chubby orange corgi, red jetpack and goggles, always hungry',
        createdByChildId: authorId,
        visualDescription:
            'Chubby orange-and-white corgi, brass goggles, red rocket jetpack.',
        imageRef: 'asset:assets/sample/char_biscuit.jpg',
        moderatedDescription:
            'Biscuit. Corgi with a jetpack. Chubby orange corgi, red jetpack and goggles, always hungry',
        status: GenStatus.ready,
      ),
      BookCharacter(
        id: 'ollie',
        name: 'Captain Ollie',
        species: 'Wise old owl',
        kidDescription: 'Round glasses, blue captain hat, knows all about stars',
        createdByChildId: authorId,
        visualDescription:
            'Silver-grey owl, round gold glasses, navy captain hat with a star.',
        imageRef: 'asset:assets/sample/char_ollie.jpg',
        moderatedDescription:
            'Captain Ollie. Wise old owl. Round glasses, blue captain hat, knows all about stars',
        status: GenStatus.ready,
      ),
    ],
    pages: [
      _p(
        1,
        authorId,
        'Pip the dragon lived in a cave at the bottom of a big hill. Every night when the sun went down he hid under his blanket because he was scared of the dark.',
        ['pip'],
      ),
      _p(
        2,
        authorId,
        'One night Biscuit zoomed down from the sky with his jetpack. "Pip! The moon fell out of the sky and landed in the forest!" he yelled.',
        ['pip', 'biscuit'],
      ),
      _p(
        3,
        authorId,
        'Pip was really scared but he wrapped his yellow scarf tight and followed Biscuit into the dark forest.',
        ['pip', 'biscuit'],
      ),
      _p(
        4,
        authorId,
        'In the middle of the forest they found Captain Ollie sitting next to a glowing round thing. "That is not the moon," said Ollie. "It is a baby star and it is lost."',
        ['pip', 'biscuit', 'ollie'],
      ),
      _p(
        5,
        authorId,
        'Biscuit\'s jetpack was out of fuel. So Pip flapped his tiny wings as hard as he could and lifted the star higher and higher.',
        ['pip', 'biscuit', 'ollie'],
      ),
      _p(
        6,
        authorId,
        'The baby star floated back into the sky and twinkled at them. Pip wasn\'t scared of the dark anymore, because now he had a star friend watching over him.',
        ['pip', 'biscuit', 'ollie'],
      ),
    ],
  );
}

StoryPage _p(int n, String author, String text, List<String> chars) => StoryPage(
  id: 'sample-page-$n',
  authorChildId: author,
  text: text,
  characterIds: chars,
  imageRef: 'asset:assets/sample/page_$n.jpg',
  moderatedText: text,
  status: GenStatus.ready,
);

const Map<String, String> _bundledSamplePageTexts = {
  'sample-page-1':
      'Pip the dragon lived in a cave at the bottom of a big hill. Every night when the sun went down he hid under his blanket because he was scared of the dark.',
  'sample-page-2':
      'One night Biscuit zoomed down from the sky with his jetpack. "Pip! The moon fell out of the sky and landed in the forest!" he yelled.',
  'sample-page-3':
      'Pip was really scared but he wrapped his yellow scarf tight and followed Biscuit into the dark forest.',
  'sample-page-4':
      'In the middle of the forest they found Captain Ollie sitting next to a glowing round thing. "That is not the moon," said Ollie. "It is a baby star and it is lost."',
  'sample-page-5':
      'Biscuit\'s jetpack was out of fuel. So Pip flapped his tiny wings as hard as he could and lifted the star higher and higher.',
  'sample-page-6':
      'The baby star floated back into the sky and twinkled at them. Pip wasn\'t scared of the dark anymore, because now he had a star friend watching over him.',
};

/// Returns the bundled pre-generated Gemini TTS asset path for an unmodified
/// page of the sample book (`The Moon Dragon`), or `null` otherwise.
String? bundledSampleAudioAsset({
  required String bookId,
  required String pageId,
  required String text,
}) {
  if (bookId != 'sample-moon-dragon') return null;
  final expected = _bundledSamplePageTexts[pageId];
  if (expected == null || expected != text.trim()) return null;
  final pageNum = pageId.replaceFirst('sample-page-', '');
  return 'assets/sample/page_$pageNum.m4a';
}
