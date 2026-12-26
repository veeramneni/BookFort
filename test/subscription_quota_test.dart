import 'dart:async';

import 'package:bookfort/services/subscription_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const free = ServerQuotaStatus(
    isPro: false,
    status: 'free',
    imagesUsed: 15,
    imagesLimit: 15,
    willRenew: false,
  );
  const plus = ServerQuotaStatus(
    isPro: true,
    status: 'active',
    imagesUsed: 15,
    imagesLimit: 100,
    willRenew: true,
  );

  for (final alreadyPending in [false, true]) {
    test('stale inactive refresh cannot clear a newer purchase '
        '(pending at refresh start: $alreadyPending)', () async {
      final syncGate = Completer<void>();
      final quota = SubscriptionQuota(
        sync: () => syncGate.future,
        read: () async => free,
      );
      final earlier = alreadyPending
          ? quota.reconcile(expectsPlus: true)
          : quota.fetch();
      final generation = quota.beginRefresh();
      if (!alreadyPending) await earlier;
      final purchase = quota.reconcile(expectsPlus: true);
      syncGate.complete();
      await earlier;
      await purchase;
      expect(quota.pending, isTrue);

      // The old RevenueCat result arrives after the newer store transaction.
      await quota.applyStoreStatus(
        generation: generation,
        active: false,
        wasPending: alreadyPending,
        quota: free,
      );
      expect(quota.pending, isTrue);
    });
  }

  test(
    'post-purchase sync replaces an older read and shares its fresh read',
    () async {
      final old = Completer<ServerQuotaStatus?>();
      final fresh = Completer<ServerQuotaStatus?>();
      final started = Completer<void>();
      var reads = 0;
      var syncs = 0;
      final quota = SubscriptionQuota(
        read: () {
          if (++reads == 1) {
            started.complete();
            return old.future;
          }
          return fresh.future;
        },
        sync: () async {
          syncs++;
        },
      );
      final before = quota.fetch();
      expect(quota.fetch(), same(before));
      await started.future;
      final after = quota.reconcile(expectsPlus: true);
      expect(quota.reconcile(expectsPlus: true), same(after));
      expect(quota.pending, isTrue);
      old.complete(free);
      await Future<void>.delayed(Duration.zero);
      expect(quota.fetch(), same(after));
      fresh.complete(plus);
      expect(await before, plus);
      expect(await after, plus);
      expect(quota.pending, isFalse);
      expect(reads, 2);
      expect(syncs, 1);
    },
  );

  test(
    'failed sync and stale Free response stay pending until Plus is confirmed',
    () async {
      var attempts = 0;
      final quota = SubscriptionQuota(
        sync: () async {
          if (++attempts == 1) throw StateError('offline');
        },
        read: () async => attempts < 3 ? free : plus,
      );
      expect(await quota.reconcile(expectsPlus: true), free);
      expect(quota.pending, isTrue);
      expect(await quota.reconcile(expectsPlus: true), free);
      expect(quota.pending, isTrue);
      expect(await quota.reconcile(expectsPlus: true), plus);
      expect(quota.pending, isFalse);
    },
  );

  test(
    'a later webhook resolves pending state even after an unreadable quota',
    () async {
      ServerQuotaStatus? server;
      final quota = SubscriptionQuota(
        read: () async => server,
        sync: () async {},
      );
      await quota.reconcile(expectsPlus: true);
      expect(quota.pending, isTrue);
      server = plus;
      expect(await quota.fetch(), plus);
      expect(quota.pending, isFalse);
      server = free;
      await quota.reconcile(expectsPlus: false);
      expect(quota.pending, isFalse);
    },
  );

  test(
    'a late pre-purchase response cannot return an obsolete Free limit',
    () async {
      final started = Completer<void>();
      final old = Completer<ServerQuotaStatus?>();
      final quota = SubscriptionQuota(
        read: () async {
          if (started.isCompleted) return plus;
          started.complete();
          return old.future;
        },
        sync: () async {},
      );
      final before = quota.fetch();
      await started.future;
      expect(await quota.reconcile(expectsPlus: true), plus);
      old.complete(free);
      expect(await before, plus);
      expect(quota.pending, isFalse);
    },
  );

  test('timed-out sync does not wedge subsequent quota fetches and a current inactive refresh clears pending', () async {
    var attempts = 0;
    final quota = SubscriptionQuota(
      sync: () async {
        if (++attempts == 1) {
          throw TimeoutException('sync-subscription timed out');
        }
      },
      read: () async => attempts < 2 ? free : plus,
    );
    expect(await quota.reconcile(expectsPlus: true), free);
    expect(quota.pending, isTrue);

    await quota.applyStoreStatus(
      generation: quota.beginRefresh(),
      active: false,
      wasPending: true,
      quota: free,
    );
    expect(quota.pending, isFalse);

    // Subsequent reconcile still succeeds after a previous timeout.
    expect(await quota.reconcile(expectsPlus: true), plus);
    expect(quota.pending, isFalse);
  });
}
