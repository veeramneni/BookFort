export interface ExistingSubscriptionState {
  last_event_id?: string | null;
  last_event_at?: string | null;
  plan_tier?: string | null;
  status?: string | null;
  current_period_ends_at?: string | null;
}

export type IncomingEventDecision =
  | { action: 'apply' }
  | { action: 'deduplicated' }
  | { action: 'stale'; reason: string };

export function isTestStoreEvent(event: Record<string, unknown>): boolean {
  // Some RevenueCat events include the dashboard app ID but omit the store.
  const bookFortTestStoreAppId = 'appff935c349f';
  return String(event.store ?? '').trim().toUpperCase() === 'TEST_STORE' ||
    event.app_id === bookFortTestStoreAppId;
}

export function parseEpochMs(raw: unknown): number | null {
  if (typeof raw === 'number' && Number.isFinite(raw) && raw > 0) {
    return Math.trunc(raw);
  }
  if (typeof raw === 'string') {
    const trimmed = raw.trim();
    if (!trimmed) return null;
    const num = Number(trimmed);
    if (Number.isFinite(num) && num > 0) {
      return Math.trunc(num);
    }
    const parsed = Date.parse(trimmed);
    if (!Number.isNaN(parsed) && parsed > 0) {
      return parsed;
    }
  }
  return null;
}

export function extractEventTimestampMs(
  event: Record<string, unknown>,
  fallbackNowMs: number = Date.now(),
): number {
  return parseEpochMs(event.event_timestamp_ms) ?? fallbackNowMs;
}

const ACTIVE_PRO_STATUSES = new Set(['active', 'trialing', 'grace_period']);

export function evaluateIncomingEvent(opts: {
  existing: ExistingSubscriptionState | null | undefined;
  eventId: string | null;
  eventType: string;
  eventTimestampMs: number;
  expiresAtMs: number | null;
  nowMs?: number;
}): IncomingEventDecision {
  const { existing, eventId, eventType, eventTimestampMs, expiresAtMs } = opts;
  const nowMs = opts.nowMs ?? Date.now();

  if (!existing) {
    return { action: 'apply' };
  }

  if (eventId && existing.last_event_id === eventId) {
    return { action: 'deduplicated' };
  }

  const existingLastEventMs = existing.last_event_at
    ? Date.parse(existing.last_event_at)
    : NaN;
  if (!Number.isNaN(existingLastEventMs) && eventTimestampMs < existingLastEventMs) {
    return { action: 'stale', reason: 'older_event_timestamp' };
  }

  const existingIsActivePro =
    existing.plan_tier === 'pro' &&
    ACTIVE_PRO_STATUSES.has(String(existing.status ?? ''));
  const existingPeriodEndsMs = existing.current_period_ends_at
    ? Date.parse(existing.current_period_ends_at)
    : NaN;

  if (
    eventType === 'EXPIRATION' &&
    existingIsActivePro &&
    expiresAtMs !== null &&
    !Number.isNaN(existingPeriodEndsMs) &&
    existingPeriodEndsMs > expiresAtMs &&
    existingPeriodEndsMs > nowMs
  ) {
    return { action: 'stale', reason: 'older_period_expiration' };
  }

  return { action: 'apply' };
}

export function resolveStateFromEvent(
  eventType: string,
  periodType: string,
  expiresAtMs: number | null,
  hasTargetEntitlement: boolean,
  nowMs: number = Date.now(),
): { planTier: 'free' | 'pro'; status: string; willRenew: boolean } {
  const stillUnexpired = expiresAtMs === null || expiresAtMs > nowMs;

  switch (eventType) {
    case 'INITIAL_PURCHASE':
    case 'RENEWAL':
    case 'UNCANCELLATION':
    case 'PRODUCT_CHANGE':
    case 'NON_RENEWING_PURCHASE': {
      if (!hasTargetEntitlement) {
        return { planTier: 'free', status: 'inactive', willRenew: false };
      }
      const isTrial = periodType === 'TRIAL';
      return {
        planTier: 'pro',
        status: isTrial ? 'trialing' : 'active',
        willRenew: eventType !== 'NON_RENEWING_PURCHASE',
      };
    }
    case 'CANCELLATION':
      // User turned off auto-renew, but retains Pro access until period ends.
      return {
        planTier: hasTargetEntitlement && stillUnexpired ? 'pro' : 'free',
        status: hasTargetEntitlement && stillUnexpired ? 'active' : 'canceled',
        willRenew: false,
      };
    case 'BILLING_ISSUE':
      return {
        planTier: hasTargetEntitlement && stillUnexpired ? 'pro' : 'free',
        status: hasTargetEntitlement && stillUnexpired
          ? 'grace_period'
          : 'billing_issue',
        willRenew: true,
      };
    case 'SUBSCRIPTION_PAUSED':
      return {
        planTier: hasTargetEntitlement && stillUnexpired ? 'pro' : 'free',
        status: hasTargetEntitlement && stillUnexpired ? 'active' : 'inactive',
        willRenew: false,
      };
    case 'EXPIRATION':
      return { planTier: 'free', status: 'expired', willRenew: false };
    default:
      return {
        planTier: hasTargetEntitlement && stillUnexpired ? 'pro' : 'free',
        status: hasTargetEntitlement && stillUnexpired ? 'active' : 'inactive',
        willRenew: stillUnexpired,
      };
  }
}
