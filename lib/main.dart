import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:storypals/app/router.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/core/env.dart';
import 'package:storypals/core/feature_flags.dart';
import 'package:storypals/core/local_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  if (AppEnv.isConfigured) {
    await Supabase.initialize(
      url: AppEnv.supabaseUrl,
      publishableKey: AppEnv.supabasePublishableKey,
    );
  }
  runApp(
    ProviderScope(
      overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      child: const StoryPalsApp(),
    ),
  );
}

class StoryPalsApp extends ConsumerWidget {
  const StoryPalsApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = SpTheme.light();

    if (!AppEnv.isConfigured && !kBypassAuthAndConsent) {
      return MaterialApp(
        title: 'StoryPals',
        debugShowCheckedModeBanner: false,
        theme: theme,
        home: const _MissingEnvScreen(),
      );
    }

    final router = ref.watch(appRouterProvider);
    return MaterialApp.router(
      title: 'StoryPals',
      debugShowCheckedModeBanner: false,
      theme: theme,
      routerConfig: router,
    );
  }
}

class _MissingEnvScreen extends StatelessWidget {
  const _MissingEnvScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: const Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'StoryPals needs Supabase environment variables.\n\n'
              'Run with:\n'
              'flutter run --dart-define-from-file=.env\n\n'
              'Or for the offline demo:\n'
              'flutter run --dart-define=BYPASS_AUTH=true --dart-define=PARENTAL_GATES=false',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}
