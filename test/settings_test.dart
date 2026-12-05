import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/models/parent_profile.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/settings/settings_screen.dart';
import 'package:bookfort/main.dart';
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
  int restoreCalls = 0;
  String? lastPurchasedId;

  @override
  Future<SubscriptionSnapshot> loadSnapshot({String? appUserId}) async =>
      _snapshot;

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

void main() {
  testWidgets(
    'settings opens from Parent Studio, opens Terms & Privacy URLs, submits feedback, and shows app version',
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
      expect(find.text('4 / 15 used'), findsOneWidget);
      expect(find.text('Best Value'), findsOneWidget);
      await tester.drag(listScrollable, const Offset(0, -180));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore Purchases'));
      await tester.pumpAndSettle();
      expect(fakeSub.restoreCalls, 1);

      await tester.tap(find.text('Upgrade').last);
      await tester.pumpAndSettle();
      expect(fakeSub.lastPurchasedId, 'annual');
      expect(find.text('BookFort Plus'), findsOneWidget);
      expect(find.text('4 / 100 used'), findsOneWidget);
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

      // Legal links open exact bookfort.app URLs.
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

      expect(openedUris, [AppLinks.termsOfService, AppLinks.privacyPolicy]);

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
}

class _StaticParentNotifier extends ParentNotifier {
  @override
  Future<ParentProfile?> build() async => null;
}
