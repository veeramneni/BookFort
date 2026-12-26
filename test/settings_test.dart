import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/models/parent_profile.dart';
import 'package:bookfort/features/auth/consent_screen.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/settings/settings_screen.dart';
import 'package:bookfort/main.dart';
import 'package:bookfort/services/account_deletion_service.dart';
import 'package:bookfort/services/app_config_service.dart';
import 'package:bookfort/services/app_info_service.dart';
import 'package:bookfort/services/feedback_service.dart';
import 'package:bookfort/services/subscription_service.dart';

class _RecordingFeedbackService extends FeedbackService {
  _RecordingFeedbackService() : super(() => throw UnimplementedError());

  FeedbackCategory? lastCategory;
  String? lastMessage;
  int? lastRating;
  String? lastVersion;
  String? lastPlatform;

  @override
  Future<String?> submit({
    required FeedbackCategory category,
    required String message,
    int? rating,
    required String appVersion,
    required String platform,
  }) async {
    lastCategory = category;
    lastMessage = message;
    lastRating = rating;
    lastVersion = appVersion;
    lastPlatform = platform;
    return null;
  }
}

class _FakeSubscriptionService extends SubscriptionService {
  _FakeSubscriptionService(this._snapshot);

  SubscriptionSnapshot _snapshot;
  Completer<void>? loadStarted;
  Completer<void>? loadGate;
  int restoreCalls = 0;
  int logOutCalls = 0;
  String? lastPurchasedId;

  @override
  Future<void> logOut() async {
    logOutCalls++;
  }

  @override
  Future<SubscriptionSnapshot> loadSnapshot({String? appUserId}) async {
    final snapshot = _snapshot;
    loadStarted?.complete();
    await loadGate?.future;
    return snapshot;
  }

  @override
  Future<SubscriptionActionResult> purchase(
    SubscriptionPlanOption option, {
    String? appUserId,
  }) async {
    lastPurchasedId = option.id;
    _snapshot = SubscriptionSnapshot(
      isConfigured: true,
      isPro: true,
      planTitle: 'BookFort Plus',
      statusSummary: 'Active · Renews Jan 3, 2027',
      imagesUsed: _snapshot.imagesUsed,
      imagesLimit: kProMonthlyImageLimit,
      willRenew: true,
      managementUrl: 'https://apps.apple.com/account/subscriptions',
      packages: _snapshot.packages,
    );
    return SubscriptionActionResult(
      snapshot: _snapshot,
      message: 'Welcome to BookFort Plus!',
    );
  }

  @override
  Future<SubscriptionActionResult> restore({String? appUserId}) async {
    restoreCalls++;
    return SubscriptionActionResult(
      snapshot: _snapshot,
      message: 'No active subscriptions were found for this store account.',
    );
  }
}

class _RecordingAccountDeletionService extends AccountDeletionService {
  _RecordingAccountDeletionService({
    this.errorToReturn,
    this.requireManualAppleFallback = false,
  }) : super(() => throw UnimplementedError());

  final String? errorToReturn;
  final bool requireManualAppleFallback;
  int calls = 0;
  final List<bool> manualFallbackFlags = [];

  @override
  Future<AccountDeletionResult> deleteAccount({
    bool allowManualAppleRevoke = false,
  }) async {
    calls++;
    manualFallbackFlags.add(allowManualAppleRevoke);
    if (errorToReturn != null) {
      return AccountDeletionResult(
        status: AccountDeletionStatus.failed,
        message: errorToReturn,
      );
    }
    if (requireManualAppleFallback && !allowManualAppleRevoke) {
      return const AccountDeletionResult(
        status: AccountDeletionStatus.appleManualFallbackAvailable,
        message:
            'The Sign in with Apple credential does not match the Apple ID linked to this BookFort account.',
      );
    }
    return AccountDeletionResult(
      status: AccountDeletionStatus.deleted,
      appleManualRevokeRequired: allowManualAppleRevoke,
    );
  }
}

void main() {
  test('a delayed Free refresh cannot replace a completed Plus purchase', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = _FakeSubscriptionService(SubscriptionSnapshot.unconfiguredFree);
    final container = ProviderContainer(overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      subscriptionServiceProvider.overrideWithValue(store),
    ]);
    addTearDown(container.dispose);
    await container.read(parentProfileProvider.future);
    await container.read(subscriptionProvider.future);
    final notifier = container.read(subscriptionProvider.notifier);
    store.loadStarted = Completer<void>();
    store.loadGate = Completer<void>();
    final refresh = notifier.refresh();
    await store.loadStarted!.future;
    await notifier.purchase(const SubscriptionPlanOption(
      id: 'monthly', title: 'Monthly', description: 'Plus',
      priceString: r'$4.99', periodLabel: 'per month',
    ));
    expect(container.read(subscriptionProvider).requireValue.isPro, isTrue);
    store.loadGate!.complete();
    await refresh;
    expect(container.read(subscriptionProvider).requireValue.isPro, isTrue);
  });

  testWidgets('standalone paywall bounds tablet width and opens both legal links',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final opened = <Uri>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        subscriptionServiceProvider.overrideWithValue(
          _FakeSubscriptionService(SubscriptionSnapshot.unconfiguredFree),
        ),
        urlOpenerProvider.overrideWithValue((uri) async {
          opened.add(uri);
          return true;
        }),
      ],
      child: MaterialApp(
        theme: SpTheme.light(),
        home: const SettingsScreen(subscriptionOnly: true),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(ListView)).width, 680);
    await tester.tap(find.text('Terms of Service'));
    await tester.pumpAndSettle();
    expect(opened, [AppLinks.termsOfService]);
    await tester.tap(find.text('Privacy Policy'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Privacy Policy'), findsOneWidget);
  });

  testWidgets(
    'settings opens from Parent Studio, opens Terms externally and Privacy in-app, submits feedback, and shows app version',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final openedUris = <Uri>[];
      final fakeFeedback = _RecordingFeedbackService();
      final fakeSub = _FakeSubscriptionService(
        const SubscriptionSnapshot(
          isConfigured: true,
          isPro: false,
          planTitle: 'Free Plan',
          statusSummary:
              'Includes 15 AI illustrations/month. Upgrade to BookFort Plus for 100 illustrations/month.',
          imagesUsed: 4,
          imagesLimit: kFreeMonthlyImageLimit,
          packages: [
            SubscriptionPlanOption(
              id: 'monthly',
              title: 'Monthly',
              description: '100 illustrations/month',
              priceString: r'$4.99',
              periodLabel: 'per month',
            ),
            SubscriptionPlanOption(
              id: 'annual',
              title: 'Annual',
              description: 'Save 35%',
              priceString: r'$39.99',
              periodLabel: 'per year',
              isAnnual: true,
            ),
          ],
        ),
      );

      final container = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          urlOpenerProvider.overrideWithValue((uri) async {
            openedUris.add(uri);
            return true;
          }),
          feedbackServiceProvider.overrideWithValue(fakeFeedback),
          currentAppConfigProvider.overrideWithValue(
            const AppConfig(isLoadedFromServer: true, tiers: {
              'free': {'monthly_image_limit': 125},
              'pro': {'monthly_image_limit': 125},
            }),
          ),
          subscriptionServiceProvider.overrideWithValue(fakeSub),
          appVersionProvider.overrideWith(
            (_) async => const AppVersionInfo(
              appName: 'BookFort',
              version: '1.2.3',
              buildNumber: '42',
              platform: 'ios',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Start in Parent Studio (activeKid == null).
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BookFortApp(),
        ),
      );
      await tester.pumpAndSettle();
      container.read(activeKidProvider.notifier).exit();
      await tester.pumpAndSettle();

      // Open Settings from Parent Studio AppBar.
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);

      // Verify RevenueCat plans, Restore Purchases, and upgrade flow.
      final listScrollable = find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      );
      expect(find.text('Free Plan'), findsOneWidget);
      expect(find.text('4 / 125 used'), findsOneWidget);
      expect(find.textContaining('both include 125'), findsOneWidget);
      expect(find.text('125 illustrations per month'), findsNWidgets(2));
      expect(find.text('100 illustrations/month'), findsNothing);
      expect(find.text('Save 35%'), findsOneWidget);
      expect(find.text('Best Value'), findsOneWidget);
      await Scrollable.ensureVisible(tester.element(find.text('Restore Purchases')), alignment: 0.7);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore Purchases'));
      await tester.pumpAndSettle();
      expect(fakeSub.restoreCalls, 1);

      await tester.tap(find.text('Upgrade').last);
      await tester.pumpAndSettle();
      expect(fakeSub.lastPurchasedId, 'annual');
      expect(find.text('BookFort Plus'), findsOneWidget);
      expect(find.text('4 / 125 used'), findsOneWidget);
      expect(find.text('Manage Subscription'), findsOneWidget);

      // Leave Feedback flow.
      await tester.scrollUntilVisible(
        find.text('Leave Feedback'),
        150,
        scrollable: listScrollable,
      );
      await tester.tap(find.text('Leave Feedback'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('🐛 Bug'));
      await tester.tap(find.byTooltip('5 stars'));
      await tester.enterText(
        find.byType(TextField).first,
        'My kids love painting dragons!',
      );
      await tester.tap(find.text('Send Feedback'));
      await tester.pumpAndSettle();

      expect(fakeFeedback.lastCategory, FeedbackCategory.bug);
      expect(fakeFeedback.lastRating, 5);
      expect(fakeFeedback.lastMessage, 'My kids love painting dragons!');
      expect(fakeFeedback.lastVersion, '1.2.3+42');
      expect(fakeFeedback.lastPlatform, 'ios');

      // Only the terms leave the app.
      await tester.scrollUntilVisible(
        find.text('Terms of Service'),
        150,
        scrollable: listScrollable,
      );
      await tester.tap(find.text('Terms of Service'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Privacy Policy'),
        150,
        scrollable: listScrollable,
      );
      await tester.tap(find.text('Privacy Policy'));
      await tester.pumpAndSettle();

      expect(openedUris, [AppLinks.termsOfService]);
      expect(find.text('Who receives information'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // App version displayed at bottom.
      await tester.scrollUntilVisible(
        find.text('Version 1.2.3 (42)'),
        200,
        scrollable: listScrollable,
      );
      expect(find.text('Version 1.2.3 (42)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings renders cleanly on narrow 320px width', (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
          subscriptionServiceProvider.overrideWithValue(
            _FakeSubscriptionService(SubscriptionSnapshot.unconfiguredFree),
          ),
          appVersionProvider.overrideWith(
            (_) async => const AppVersionInfo(
              appName: 'BookFort',
              version: '1.0.0',
              buildNumber: '1',
              platform: 'ios',
            ),
          ),
        ],
        child: MaterialApp(theme: SpTheme.light(), home: const SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Free Plan'), findsOneWidget);
    expect(find.text('15 / month'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('ServerQuotaStatus parses Free and Pro payloads cleanly', () {
    final free = ServerQuotaStatus.fromJson({
      'plan_tier': 'free',
      'status': 'inactive',
      'is_pro': false,
      'images_used': 7,
      'images_limit': 15,
      'will_renew': false,
    });
    expect(free.isPro, isFalse);
    expect(free.imagesUsed, 7);
    expect(free.imagesLimit, 15);

    final pro = ServerQuotaStatus.fromJson({
      'plan_tier': 'pro',
      'status': 'active',
      'is_pro': true,
      'images_used': 22,
      'images_limit': 100,
      'will_renew': true,
      'current_period_ends_at': '2027-01-03T00:00:00Z',
    });
    expect(pro.isPro, isTrue);
    expect(pro.imagesUsed, 22);
    expect(pro.imagesLimit, 100);
    expect(pro.willRenew, isTrue);
    expect(pro.expirationDate?.year, 2027);
  });

  test('formatCoarseOsMajor strips build strings and keeps major OS only', () {
    expect(
      formatCoarseOsMajor(
        platform: TargetPlatform.iOS,
        rawVersion: 'Version 18.2.1 (Build 22C161)',
      ),
      'iOS 18',
    );
    expect(
      formatCoarseOsMajor(
        platform: TargetPlatform.android,
        rawVersion: '5.15.148-android14-11-g123456',
      ),
      'Android 14',
    );
    expect(
      formatCoarseOsMajor(
        platform: TargetPlatform.android,
        rawVersion: 'REL 15 (SDK 35)',
      ),
      'Android 15',
    );
    expect(
      formatCoarseOsMajor(
        platform: TargetPlatform.android,
        rawVersion: 'Linux 6.1.0-custom-kernel',
      ),
      'Android',
    );
    expect(
      formatCoarseOsMajor(
        platform: TargetPlatform.macOS,
        rawVersion: 'Version 15.3 (Build 24D60)',
      ),
      'macOS 15',
    );
    expect(
      formatCoarseOsMajor(
        platform: TargetPlatform.iOS,
        rawVersion: 'anything',
        isWeb: true,
      ),
      'Web',
    );
  });

  testWidgets(
    'Delete Account requires typing DELETE, warns active Pro subscribers, and logs out on success',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final openedUris = <Uri>[];
      final fakeDelete = _RecordingAccountDeletionService();
      final fakeSub = _FakeSubscriptionService(
        const SubscriptionSnapshot(
          isConfigured: true,
          isPro: true,
          planTitle: 'BookFort Plus',
          statusSummary: 'Active · Renews Jan 3, 2027',
          imagesUsed: 12,
          imagesLimit: kProMonthlyImageLimit,
          willRenew: true,
          managementUrl: 'https://apps.apple.com/account/subscriptions',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            accountManagementEnabledProvider.overrideWithValue(true),
            accountDeletionServiceProvider.overrideWithValue(fakeDelete),
            parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
            subscriptionServiceProvider.overrideWithValue(fakeSub),
            urlOpenerProvider.overrideWithValue((uri) async {
              openedUris.add(uri);
              return true;
            }),
            appVersionProvider.overrideWith(
              (_) async => const AppVersionInfo(
                appName: 'BookFort',
                version: '1.2.3',
                buildNumber: '42',
                platform: 'ios',
              ),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listScrollable = find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Delete Account'),
        200,
        scrollable: listScrollable,
      );
      await tester.ensureVisible(find.text('Delete Account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Account'));
      await tester.pumpAndSettle();

      // Dialog explains permanent deletion and warns active Pro subscribers.
      expect(find.text('Delete Account?'), findsOneWidget);
      expect(find.text('Active subscription reminder'), findsOneWidget);

      // Tapping Manage Subscription inside the dialog opens store settings.
      final dialogManageSub = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Manage Subscription'),
      );
      await tester.tap(dialogManageSub);
      await tester.pumpAndSettle();
      expect(openedUris, [AppLinks.appleManageSubscriptions]);

      // Confirm button stays disabled until DELETE is typed.
      final confirmButton = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Delete Account'),
      );
      expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);

      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'delete',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(confirmButton).onPressed, isNotNull);

      await tester.tap(confirmButton);
      await tester.pumpAndSettle();

      expect(fakeDelete.calls, 1);
      expect(fakeSub.logOutCalls, 1);
      expect(
        find.text('Your account and family data have been deleted.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Delete Account keeps user signed in and shows error on failure', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final fakeDelete = _RecordingAccountDeletionService(
      errorToReturn: 'Could not delete your account right now.',
    );
    final fakeSub = _FakeSubscriptionService(
      SubscriptionSnapshot.unconfiguredFree,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          accountManagementEnabledProvider.overrideWithValue(true),
          accountDeletionServiceProvider.overrideWithValue(fakeDelete),
          parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
          subscriptionServiceProvider.overrideWithValue(fakeSub),
          appVersionProvider.overrideWith(
            (_) async => const AppVersionInfo(
              appName: 'BookFort',
              version: '1.2.3',
              buildNumber: '42',
              platform: 'android',
            ),
          ),
        ],
        child: MaterialApp(
          theme: SpTheme.light(),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listScrollable = find.descendant(
      of: find.byType(SettingsScreen),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('Delete Account'),
      200,
      scrollable: listScrollable,
    );
    await tester.ensureVisible(find.text('Delete Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Account'));
    await tester.pumpAndSettle();

    // Free plan should not show the active subscription reminder.
    expect(find.text('Active subscription reminder'), findsNothing);

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'DELETE',
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Delete Account'),
      ),
    );
    await tester.pumpAndSettle();

    expect(fakeDelete.calls, 1);
    expect(fakeSub.logOutCalls, 0);
    expect(
      find.text('Could not delete your account right now.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('ConsentScreen allows deleting account when consent is revoked', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final fakeDelete = _RecordingAccountDeletionService();
    final fakeSub = _FakeSubscriptionService(
      SubscriptionSnapshot.unconfiguredFree,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          accountManagementEnabledProvider.overrideWithValue(true),
          accountDeletionServiceProvider.overrideWithValue(fakeDelete),
          parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
          subscriptionServiceProvider.overrideWithValue(fakeSub),
        ],
        child: MaterialApp(
          theme: SpTheme.light(),
          home: const ConsentScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Delete Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Account'));
    await tester.pumpAndSettle();

    expect(find.text('Delete Account?'), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'DELETE',
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Delete Account'),
      ),
    );
    await tester.pumpAndSettle();

    expect(fakeDelete.calls, 1);
    expect(fakeSub.logOutCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Delete Account offers Apple TN3194 manual fallback when Apple revocation cannot complete',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final openedUris = <Uri>[];
      final fakeDelete = _RecordingAccountDeletionService(
        requireManualAppleFallback: true,
      );
      final fakeSub = _FakeSubscriptionService(
        SubscriptionSnapshot.unconfiguredFree,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            accountManagementEnabledProvider.overrideWithValue(true),
            accountDeletionServiceProvider.overrideWithValue(fakeDelete),
            parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
            subscriptionServiceProvider.overrideWithValue(fakeSub),
            urlOpenerProvider.overrideWithValue((uri) async {
              openedUris.add(uri);
              return true;
            }),
            appVersionProvider.overrideWith(
              (_) async => const AppVersionInfo(
                appName: 'BookFort',
                version: '1.2.3',
                buildNumber: '42',
                platform: 'ios',
              ),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listScrollable = find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Delete Account'),
        200,
        scrollable: listScrollable,
      );
      await tester.ensureVisible(find.text('Delete Account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Account'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'DELETE',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Delete Account'),
        ),
      );
      await tester.pumpAndSettle();

      // TN3194 manual fallback dialog appears with Apple Settings steps.
      expect(
        find.text('Disconnect Sign in with Apple Manually?'),
        findsOneWidget,
      );
      expect(find.textContaining('Stop Using Apple ID'), findsOneWidget);

      await tester.tap(find.text('Delete Account Anyway'));
      await tester.pumpAndSettle();

      // Post-deletion confirmation dialog shows manual Apple instructions + link.
      expect(find.text('Account Deleted'), findsOneWidget);
      await tester.tap(find.text('Open account.apple.com'));
      await tester.pumpAndSettle();
      expect(openedUris, [Uri.parse('https://account.apple.com')]);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      expect(fakeDelete.calls, 2);
      expect(fakeDelete.manualFallbackFlags, [false, true]);
      expect(fakeSub.logOutCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );
}

class _StaticParentNotifier extends ParentNotifier {
  @override
  Future<ParentProfile?> build() async => null;
}
