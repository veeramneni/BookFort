import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/data/repositories/book_repository.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_hub_screen.dart';
import 'package:bookfort/features/family/family_providers.dart';

class _FakeCollabBookRepository extends BookRepository {
  _FakeCollabBookRepository(this.serverBooks)
    : super(
        SupabaseClient(
          'https://example.supabase.co',
          'anon-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  List<Book> serverBooks;
  final List<(String bookId, String coauthorChildId)> removeCalls = [];
  final List<String> revokeInviteCalls = [];
  String inviteCode = 'DRAGON-482';

  @override
  Future<List<Book>> fetchBooks() async => [...serverBooks];

  @override
  Future<Map<String, List<BookActivityEvent>>> fetchRecentActivity({
    int limit = 60,
  }) async => const {};

  @override
  Future<Map<String, dynamic>> createInvite({
    required String bookId,
    required String inviterChildId,
  }) async => {'id': 'inv-1', 'code': inviteCode, 'book_id': bookId};

  @override
  Future<int> revokeBookInvites(String bookId) async {
    revokeInviteCalls.add(bookId);
    return 1;
  }

  @override
  Future<Map<String, dynamic>> removeBookCoauthor({
    required String bookId,
    required String coauthorChildId,
  }) async {
    removeCalls.add((bookId, coauthorChildId));
    final idx = serverBooks.indexWhere((b) => b.id == bookId);
    if (idx < 0) return const {'removed': true, 'left_book': false};
    final book = serverBooks[idx];
    final ownerId = book.ownerAuthor?.childId;
    final leaving =
        ownerId != null &&
        book.authors.any((a) => a.childId == coauthorChildId && !a.isOwner) &&
        !_myChildIds.contains(ownerId);

    if (leaving) {
      serverBooks = serverBooks.where((b) => b.id != bookId).toList();
      return {
        'removed': true,
        'left_book': true,
        'owner_child_id': ownerId,
      };
    }

    final remaining = book.authors
        .where((a) => a.childId != coauthorChildId)
        .toList();
    serverBooks[idx] = book.copyWith(
      authors: remaining,
      turnMode: TurnMode.solo,
      currentTurnChildId: ownerId,
      pages: [
        for (final p in book.pages)
          p.authorChildId == coauthorChildId && ownerId != null
              ? p.copyWith(authorChildId: ownerId)
              : p,
      ],
      characters: [
        for (final c in book.characters)
          c.createdByChildId == coauthorChildId && ownerId != null
              ? c.copyWith(createdByChildId: ownerId)
              : c,
      ],
    );
    return {
      'removed': true,
      'left_book': false,
      'owner_child_id': ownerId,
    };
  }

  Set<String> _myChildIds = const {};
}

class _StaticChildrenNotifier extends ChildrenNotifier {
  _StaticChildrenNotifier(this._kids);
  final List<ChildProfile> _kids;

  @override
  List<ChildProfile> build() => _kids;
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Book makeSharedBook({
    required String id,
    required BookAuthor owner,
    required BookAuthor coauthor,
  }) {
    final now = DateTime(2026, 12, 4, 12);
    return Book(
      id: id,
      title: 'Starlight Harbor',
      storyIdea: 'Two friends sail across the clouds.',
      artStyleId: 'watercolor',
      ageBand: AgeBand.ages8to10,
      authors: [owner, coauthor],
      turnMode: TurnMode.takeTurns,
      currentTurnChildId: coauthor.childId,
      characters: [
        BookCharacter(
          id: 'char-1',
          name: 'Captain Pip',
          species: 'Fox',
          kidDescription: 'Wears a bright red hat.',
          createdByChildId: coauthor.childId,
        ),
      ],
      pages: [
        StoryPage(
          id: 'page-1',
          authorChildId: owner.childId,
          pageNumber: 1,
          text: 'The ship floated up into the clouds.',
        ),
        StoryPage(
          id: 'page-2',
          authorChildId: coauthor.childId,
          pageNumber: 2,
          text: 'Captain Pip spotted a glowing lighthouse.',
        ),
      ],
      createdAt: now,
      updatedAt: now,
    );
  }

  testWidgets(
    'owner parent can remove a cross-family co-author and revoke pending invite codes',
    (tester) async {
      const ownerChild = ChildProfile(
        id: 'child-owner',
        parentId: 'parent-a',
        nickname: 'Maya',
        avatarKey: 'fox',
        ageBand: AgeBand.ages8to10,
        pinHash: '',
      );
      const bookId = '11111111-1111-4111-8111-111111111111';
      final sharedBook = makeSharedBook(
        id: bookId,
        owner: const BookAuthor(
          childId: 'child-owner',
          nickname: 'Maya',
          avatarKey: 'fox',
          isOwner: true,
        ),
        coauthor: const BookAuthor(
          childId: 'child-friend',
          nickname: 'Leo',
          avatarKey: 'owl',
          isOwner: false,
        ),
      );
      final fakeRepo = _FakeCollabBookRepository([sharedBook])
        .._myChildIds = {'child-owner'};

      final container = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          isRemoteModeProvider.overrideWithValue(true),
          bookRepositoryProvider.overrideWithValue(fakeRepo),
          childrenProvider.overrideWith(
            () => _StaticChildrenNotifier([ownerChild]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(libraryProvider.notifier).refresh();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const FamilyHubScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Remove Co-Author'), findsOneWidget);
      expect(find.text('Leave Shared Book'), findsNothing);
      expect(find.text('Invite Friend'), findsNothing);

      await tester.tap(find.text('Remove Co-Author'));
      await tester.pumpAndSettle();

      expect(find.text('Remove Leo as co-author?'), findsOneWidget);
      expect(
        find.textContaining('immediately lose access'),
        findsOneWidget,
      );

      // Confirm removal in dialog.
      await tester.tap(find.text('Remove Co-Author').last);
      await tester.pumpAndSettle();

      expect(fakeRepo.removeCalls, [(bookId, 'child-friend')]);
      final updated = container.read(bookProvider(bookId))!;
      expect(updated.authors.map((a) => a.childId), ['child-owner']);
      expect(updated.turnMode, TurnMode.solo);
      expect(updated.currentTurnChildId, 'child-owner');
      expect(updated.pages.every((p) => p.authorChildId == 'child-owner'), isTrue);
      expect(
        updated.characters.every((c) => c.createdByChildId == 'child-owner'),
        isTrue,
      );

      // Now solo again: Invite Friend appears, and its dialog can revoke the code.
      expect(find.text('Invite Friend'), findsOneWidget);
      expect(find.text('Remove Co-Author'), findsNothing);

      await tester.tap(find.text('Invite Friend'));
      await tester.pumpAndSettle();
      expect(find.text('DRAGON-482'), findsOneWidget);
      expect(find.text('Revoke Invite Code'), findsOneWidget);

      await tester.tap(find.text('Revoke Invite Code'));
      await tester.pumpAndSettle();

      expect(fakeRepo.revokeInviteCalls, [bookId]);
      expect(find.text('DRAGON-482'), findsNothing);
    },
  );

  testWidgets(
    'co-author parent sees Leave Shared Book and leaving removes the book from their library',
    (tester) async {
      const friendChild = ChildProfile(
        id: 'child-friend',
        parentId: 'parent-b',
        nickname: 'Leo',
        avatarKey: 'owl',
        ageBand: AgeBand.ages8to10,
        pinHash: '',
      );
      const bookId = '22222222-2222-4222-8222-222222222222';
      final sharedBook = makeSharedBook(
        id: bookId,
        owner: const BookAuthor(
          childId: 'child-owner',
          nickname: 'Maya',
          avatarKey: 'fox',
          isOwner: true,
        ),
        coauthor: const BookAuthor(
          childId: 'child-friend',
          nickname: 'Leo',
          avatarKey: 'owl',
          isOwner: false,
        ),
      );
      final fakeRepo = _FakeCollabBookRepository([sharedBook])
        .._myChildIds = {'child-friend'};

      final container = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          isRemoteModeProvider.overrideWithValue(true),
          bookRepositoryProvider.overrideWithValue(fakeRepo),
          childrenProvider.overrideWith(
            () => _StaticChildrenNotifier([friendChild]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(libraryProvider.notifier).refresh();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const FamilyHubScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Leave Shared Book'), findsOneWidget);
      expect(find.text('Remove Co-Author'), findsNothing);
      expect(find.text('Invite Friend'), findsNothing);

      await tester.tap(find.text('Leave Shared Book'));
      await tester.pumpAndSettle();

      expect(find.text('Leave "Starlight Harbor"?'), findsOneWidget);
      await tester.tap(find.text('Leave Book'));
      await tester.pumpAndSettle();

      expect(fakeRepo.removeCalls, [(bookId, 'child-friend')]);
      expect(container.read(bookProvider(bookId)), isNull);
      expect(find.text('Starlight Harbor'), findsNothing);
    },
  );

  test(
    'offline demo mode removes a sibling co-author, transfers ownership, and logs activity',
    () async {
      final container = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final kids = container.read(childrenProvider);
      final notifier = container.read(libraryProvider.notifier);
      final book = notifier.createBook(
        title: 'Sibling Quest',
        storyIdea: 'Two siblings explore a treehouse.',
        artStyleId: 'comic',
        ageBand: AgeBand.ages8to10,
        authors: kids.take(2).toList(),
        turnMode: TurnMode.takeTurns,
      );

      expect(book.isCollaborative, isTrue);
      expect(book.ownerAuthor?.childId, kids[0].id);
      expect(book.coauthors.map((a) => a.childId), [kids[1].id]);

      await notifier.removeBookCoauthor(
        bookId: book.id,
        coauthorChildId: kids[1].id,
      );

      final updated = container.read(bookProvider(book.id))!;
      expect(updated.isCollaborative, isFalse);
      expect(updated.authors.map((a) => a.childId), [kids[0].id]);
      expect(updated.turnMode, TurnMode.solo);
      expect(updated.currentTurnChildId, kids[0].id);
      expect(
        updated.activity.map((e) => e.eventType),
        contains(BookEventType.coauthorRemoved),
      );
    },
  );
}
