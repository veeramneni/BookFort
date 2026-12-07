import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/core/sharing_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bookfort/features/auth/consent_screen.dart';
import 'package:bookfort/features/auth/sign_in_screen.dart';
import 'package:bookfort/features/book/book_reader_screen.dart';
import 'package:bookfort/features/book/character_studio_screen.dart';
import 'package:bookfort/features/book/create_book_screen.dart';
import 'package:bookfort/features/book/page_editor_screen.dart';
import 'package:bookfort/features/family/family_hub_screen.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/family/kid_home_screen.dart';
import 'package:bookfort/features/settings/settings_screen.dart';
import 'package:bookfort/ui/components.dart';

class _RouterRefreshNotifier extends ChangeNotifier {
  _RouterRefreshNotifier(Ref ref) {
    ref.listen(parentProfileProvider, (_, _) => notifyListeners());
    ref.listen(activeKidProvider, (_, _) => notifyListeners());
  }
}

final appRouterProvider = Provider<GoRouter>((ref) {
  final refreshNotifier = _RouterRefreshNotifier(ref);

  final router = GoRouter(
    initialLocation: '/kid',
    refreshListenable: refreshNotifier,
    redirect: (context, state) {
      final parentAsync = ref.read(parentProfileProvider);
      final activeKid = ref.read(activeKidProvider);
      final path = state.uri.path;

      if (parentAsync.isLoading && !parentAsync.hasValue) {
        return path == '/loading' ? null : '/loading';
      }

      final parent = parentAsync.asData?.value;
      if (parent == null) {
        return path == '/sign-in' ? null : '/sign-in';
      }
      if (!parent.hasVerifiedConsent) {
        return path == '/consent' ? null : '/consent';
      }
      if (activeKid != null) {
        return path.startsWith('/kid') ? null : '/kid';
      }
      return path.startsWith('/family') ? null : '/family';
    },
    routes: [
      GoRoute(path: '/loading', builder: (_, _) => const AppLoadingScreen()),
      GoRoute(path: '/sign-in', builder: (_, _) => const SignInScreen()),
      GoRoute(path: '/consent', builder: (_, _) => const ConsentScreen()),
      GoRoute(
        path: '/family',
        builder: (_, _) => const FamilyHubScreen(),
        routes: [
          GoRoute(path: 'settings', builder: (_, _) => const SettingsScreen()),
        ],
      ),
      GoRoute(
        path: '/kid',
        builder: (_, _) => const KidHomeScreen(),
        routes: [
          GoRoute(
            path: 'new-book',
            builder: (_, _) => const CreateBookScreen(),
          ),
          GoRoute(
            path: 'book/:id/characters',
            builder: (_, state) => _WritingRoute(
              bookId: state.pathParameters['id']!,
              child: CharacterStudioScreen(bookId: state.pathParameters['id']!),
            ),
          ),
          GoRoute(
            path: 'book/:id/write',
            builder: (_, state) => _WritingRoute(
              bookId: state.pathParameters['id']!,
              child: PageEditorScreen(bookId: state.pathParameters['id']!),
            ),
          ),
          GoRoute(
            path: 'book/:id/read',
            builder: (_, state) =>
                BookReaderScreen(bookId: state.pathParameters['id']!),
          ),
        ],
      ),
    ],
  );

  ref.onDispose(() {
    refreshNotifier.dispose();
    router.dispose();
  });

  return router;
});

class _WritingRoute extends ConsumerWidget {
  const _WritingRoute({required this.bookId, required this.child});
  final String bookId;
  final Widget child;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(bookProvider(bookId));
    if (book?.isCollaborative != true) return child;
    final kid = ref.watch(activeKidProvider);
    return SharedWritingGuard(key: ValueKey((bookId, kid?.id)), child: child);
  }
}
