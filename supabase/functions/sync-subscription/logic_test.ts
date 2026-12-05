import assert from 'node:assert/strict';
import test from 'node:test';
import {
  evaluateSyncSnapshot,
  extractSnapshotTimestampMs,
} from './logic.ts';

test('stale sync-subscription lookup started before a renewal cannot downgrade Plus to Free', () => {
  // T0: sync-subscription starts fetching RevenueCat (user was still Free).
  const syncStartedAtMs = Date.parse('2026-12-04T08:00:00.000Z');
  const rcResponse = {
    request_date_ms: Date.parse('2026-12-04T08:00:00.200Z'),
  };

  // T1: renewal webhook lands and activates BookFort Plus in Postgres.
  const dbAfterRenewal = {
    plan_tier: 'pro',
    status: 'active',
    will_renew: true,
    last_event_at: '2026-12-04T08:00:01.000Z',
    current_period_ends_at: '2027-01-04T08:00:01.000Z',
  };

  // T2: slow RevenueCat lookup from T0 finally finishes with Free state.
  const nowAtWriteMs = Date.parse('2026-12-04T08:00:03.000Z');
  const snapshotMs = extractSnapshotTimestampMs(rcResponse, syncStartedAtMs);

  const decision = evaluateSyncSnapshot({
    existing: dbAfterRenewal,
    snapshotMs,
    incomingPlanTier: 'free',
    incomingExpiresMs: Date.parse('2026-12-03T08:00:00.000Z'),
    nowMs: nowAtWriteMs,
  });

  assert.deepEqual(decision, {
    action: 'stale',
    reason: 'older_than_last_event',
  });
});

test('stale lookup without request_date_ms falls back to pre-fetch syncStartedAtMs and is still rejected', () => {
  const syncStartedAtMs = Date.parse('2026-12-04T08:00:00.000Z');
  const dbAfterRenewal = {
    plan_tier: 'pro',
    status: 'active',
    will_renew: true,
    last_event_at: '2026-12-04T08:00:01.000Z',
    current_period_ends_at: '2027-01-04T08:00:01.000Z',
  };

  const snapshotMs = extractSnapshotTimestampMs({}, syncStartedAtMs);
  assert.equal(snapshotMs, syncStartedAtMs);

  const decision = evaluateSyncSnapshot({
    existing: dbAfterRenewal,
    snapshotMs,
    incomingPlanTier: 'free',
    incomingExpiresMs: null,
    nowMs: Date.parse('2026-12-04T08:00:05.000Z'),
  });

  assert.deepEqual(decision, {
    action: 'stale',
    reason: 'older_than_last_event',
  });
});

test('fresh sync-subscription lookup after purchase upgrades Free to Plus', () => {
  const syncStartedAtMs = Date.parse('2026-12-04T08:05:00.000Z');
  const dbBeforePurchase = {
    plan_tier: 'free',
    status: 'expired',
    will_renew: false,
    last_event_at: '2026-12-03T08:00:00.000Z',
    current_period_ends_at: '2026-12-03T08:00:00.000Z',
  };

  const snapshotMs = extractSnapshotTimestampMs(
    { request_date_ms: Date.parse('2026-12-04T08:05:00.100Z') },
    syncStartedAtMs,
  );
  const decision = evaluateSyncSnapshot({
    existing: dbBeforePurchase,
    snapshotMs,
    incomingPlanTier: 'pro',
    incomingExpiresMs: Date.parse('2027-01-04T08:05:00.000Z'),
    nowMs: Date.parse('2026-12-04T08:05:01.000Z'),
  });

  assert.deepEqual(decision, { action: 'apply' });
});
