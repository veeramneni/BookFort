import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:storypals/features/auth/consent_screen.dart';
import 'package:storypals/features/auth/sign_in_screen.dart';
import 'package:storypals/features/book/book_reader_screen.dart';
import 'package:storypals/features/book/character_studio_screen.dart';
import 'package:storypals/features/book/create_book_screen.dart';
import 'package:storypals/features/book/page_editor_screen.dart';
import 'package:storypals/features/family/family_hub_screen.dart';
import 'package:storypals/features/family/family_providers.dart';
import 'package:storypals/features/family/kid_home_screen.dart';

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
      return path == '/family' ? null : '/family';
    },
    routes: [
      GoRoute(
        path: '/loading',
        builder: (_, _) =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
      GoRoute(path: '/sign-in', builder: (_, _) => const SignInScreen()),
      GoRoute(path: '/consent', builder: (_, _) => const ConsentScreen()),
      GoRoute(path: '/family', builder: (_, _) => const FamilyHubScreen()),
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
            builder: (_, state) =>
                CharacterStudioScreen(bookId: state.pathParameters['id']!),
          ),
          GoRoute(
            path: 'book/:id/write',
            builder: (_, state) =>
                PageEditorScreen(bookId: state.pathParameters['id']!),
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
