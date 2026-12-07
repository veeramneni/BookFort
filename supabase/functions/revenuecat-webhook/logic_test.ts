import assert from 'node:assert/strict';
import test from 'node:test';
import {
  evaluateIncomingEvent,
  extractEventTimestampMs,
  isTestStoreEvent,
  resolveStateFromEvent,
} from './logic.ts';

test('Test Store events are ignored while Apple and Google sandbox events are kept', () => {
  assert.equal(isTestStoreEvent({ store: 'TEST_STORE' }), true);
  assert.equal(isTestStoreEvent({ app_id: 'appff935c349f' }), true);
  assert.equal(isTestStoreEvent({ store: 'APP_STORE', environment: 'SANDBOX' }), false);
  assert.equal(isTestStoreEvent({ store: 'PLAY_STORE', environment: 'SANDBOX' }), false);
  assert.equal(isTestStoreEvent({ store: 'PROMOTIONAL' }), false);
});

test('delayed older EXPIRATION cannot downgrade an account renewed to Plus', () => {
  const nowMs = Date.parse('2026-12-03T20:00:00Z');
  const renewalEventMs = Date.parse('2026-12-03T19:05:00Z');
  const renewalExpiresMs = Date.parse('2027-01-03T19:05:00Z');

  // 1. Renewal arrives first and activates BookFort Plus.
  const renewalDecision = evaluateIncomingEvent({
    existing: null,
    eventId: 'evt-renewal-2',
    eventType: 'RENEWAL',
    eventTimestampMs: renewalEventMs,
    expiresAtMs: renewalExpiresMs,
    nowMs,
  });
  assert.equal(renewalDecision.action, 'apply');
  const renewalState = resolveStateFromEvent(
    'RENEWAL',
    'NORMAL',
    renewalExpiresMs,
    true,
    nowMs,
  );
  assert.equal(renewalState.planTier, 'pro');
  assert.equal(renewalState.status, 'active');

  const storedAfterRenewal = {
    last_event_id: 'evt-renewal-2',
    last_event_at: new Date(renewalEventMs).toISOString(),
    plan_tier: renewalState.planTier,
    status: renewalState.status,
    current_period_ends_at: new Date(renewalExpiresMs).toISOString(),
  };

  // 2. Older EXPIRATION arrives late with a different event ID -> MUST be ignored as stale!
  const olderExpirationEventMs = Date.parse('2026-12-03T19:00:00Z');
  const olderPeriodEndMs = Date.parse('2026-12-03T19:00:00Z');
  const staleDecision = evaluateIncomingEvent({
    existing: storedAfterRenewal,
    eventId: 'evt-expiration-1',
    eventType: 'EXPIRATION',
    eventTimestampMs: olderExpirationEventMs,
    expiresAtMs: olderPeriodEndMs,
    nowMs,
  });
  assert.deepEqual(staleDecision, {
    action: 'stale',
    reason: 'older_event_timestamp',
  });
});

test('older billing period EXPIRATION is rejected even when timestamps tie', () => {
  const nowMs = Date.parse('2026-12-03T20:00:00Z');
  const eventMs = Date.parse('2026-12-03T19:05:00Z');
  const existing = {
    last_event_id: 'evt-renewal-2',
    last_event_at: new Date(eventMs).toISOString(),
    plan_tier: 'pro',
    status: 'active',
    current_period_ends_at: '2027-01-03T19:05:00.000Z',
  };

  const decision = evaluateIncomingEvent({
    existing,
    eventId: 'evt-old-exp',
    eventType: 'EXPIRATION',
    eventTimestampMs: eventMs,
    expiresAtMs: Date.parse('2026-12-03T19:00:00Z'),
    nowMs,
  });
  assert.deepEqual(decision, {
    action: 'stale',
    reason: 'older_period_expiration',
  });
});

test('duplicate event ID is deduplicated and newer legitimate expiration applies', () => {
  const nowMs = Date.parse('2027-01-04T00:00:00Z');
  const existing = {
    last_event_id: 'evt-renewal-2',
    last_event_at: '2026-12-03T19:05:00.000Z',
    plan_tier: 'pro',
    status: 'active',
    current_period_ends_at: '2027-01-03T19:05:00.000Z',
  };

  const dup = evaluateIncomingEvent({
    existing,
    eventId: 'evt-renewal-2',
    eventType: 'RENEWAL',
    eventTimestampMs: Date.parse('2026-12-03T19:05:00Z'),
    expiresAtMs: Date.parse('2027-01-03T19:05:00Z'),
    nowMs,
  });
  assert.deepEqual(dup, { action: 'deduplicated' });

  const realExpiration = evaluateIncomingEvent({
    existing,
    eventId: 'evt-exp-3',
    eventType: 'EXPIRATION',
    eventTimestampMs: extractEventTimestampMs({
      event_timestamp_ms: Date.parse('2027-01-03T19:06:00Z'),
    }),
    expiresAtMs: Date.parse('2027-01-03T19:05:00Z'),
    nowMs,
  });
  assert.deepEqual(realExpiration, { action: 'apply' });
});
