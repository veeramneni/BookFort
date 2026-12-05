export interface ExistingSyncSubscriptionState {
  last_event_at?: string | null;
  plan_tier?: string | null;
  status?: string | null;
  will_renew?: boolean | null;
  current_period_ends_at?: string | null;
}

export type SyncSnapshotDecision =
  | { action: 'apply' }
  | { action: 'stale'; reason: string };

const ACTIVE_PRO_STATUSES = new Set(['active', 'trialing', 'grace_period']);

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

/**
 * Returns RevenueCat's authoritative snapshot timestamp when present, falling
 * back to the pre-fetch start time (never post-fetch `Date.now()`) so a slow
 * lookup started before a renewal can never appear newer than the renewal.
 */
export function extractSnapshotTimestampMs(
  rcJson: { request_date_ms?: unknown; request_date?: unknown } | null | undefined,
  syncStartedAtMs: number,
): number {
  return (
    parseEpochMs(rcJson?.request_date_ms) ??
    parseEpochMs(rcJson?.request_date) ??
    syncStartedAtMs
  );
}

export function isExistingRowActivePro(
  existing: ExistingSyncSubscriptionState | null | undefined,
  nowMs: number = Date.now(),
): boolean {
  if (!existing || existing.plan_tier !== 'pro') return false;
  if (!ACTIVE_PRO_STATUSES.has(String(existing.status ?? ''))) return false;
  if (existing.current_period_ends_at) {
    const endsMs = Date.parse(existing.current_period_ends_at);
    if (!Number.isNaN(endsMs) && endsMs <= nowMs) return false;
  }
  return true;
}

export function evaluateSyncSnapshot(opts: {
  existing: ExistingSyncSubscriptionState | null | undefined;
  snapshotMs: number;
  incomingPlanTier: 'free' | 'pro';
  incomingExpiresMs: number | null;
  nowMs?: number;
}): SyncSnapshotDecision {
  const { existing, snapshotMs, incomingPlanTier, incomingExpiresMs } = opts;
  const nowMs = opts.nowMs ?? Date.now();

  if (!existing) {
    return { action: 'apply' };
  }

  const existingLastMs = existing.last_event_at
    ? Date.parse(existing.last_event_at)
    : NaN;
  if (!Number.isNaN(existingLastMs) && snapshotMs < existingLastMs) {
    return { action: 'stale', reason: 'older_than_last_event' };
  }

  // Also guard against a tie or older period snapshot downgrading an active Pro period.
  const existingPeriodEndsMs = existing.current_period_ends_at
    ? Date.parse(existing.current_period_ends_at)
    : NaN;
  if (
    incomingPlanTier === 'free' &&
    isExistingRowActivePro(existing, nowMs) &&
    !Number.isNaN(existingPeriodEndsMs) &&
    existingPeriodEndsMs > nowMs &&
    (incomingExpiresMs === null || existingPeriodEndsMs > incomingExpiresMs) &&
    (Number.isNaN(existingLastMs) || snapshotMs <= existingLastMs)
  ) {
    return { action: 'stale', reason: 'older_than_active_period' };
  }

  return { action: 'apply' };
}
