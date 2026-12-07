import type { SupabaseClient } from 'jsr:@supabase/supabase-js@2';

export type PlanTier = 'default' | 'free' | 'pro';

export const FALLBACK_FREE_IMAGE_LIMIT = 15;
export const FALLBACK_PRO_IMAGE_LIMIT = 100;

interface AppConfigRow {
  plan_tier: string;
  value: unknown;
}

function parsePositiveInt(raw: unknown): number | null {
  if (typeof raw === 'number' && Number.isInteger(raw) && raw > 0) {
    return raw;
  }
  return null;
}

/**
 * Reads an integer setting from `public.app_config` for the given `planTier`
 * (falling back to `'default'`, then `fallback` if missing or unmigrated).
 */
export async function getAppConfigInt(
  admin: SupabaseClient,
  key: string,
  planTier: PlanTier,
  fallback: number,
): Promise<number> {
  try {
    const tiers = planTier === 'default' ? ['default'] : [planTier, 'default'];
    const { data, error } = await admin
      .from('app_config')
      .select('plan_tier, value')
      .eq('key', key)
      .in('plan_tier', tiers);

    if (error || !data || data.length === 0) return fallback;

    const rows = data as AppConfigRow[];
    const exact = rows.find((r) => r.plan_tier === planTier);
    const chosen = exact ?? rows.find((r) => r.plan_tier === 'default');
    const parsed = parsePositiveInt(chosen?.value);
    return parsed ?? fallback;
  } catch {
    return fallback;
  }
}

/**
 * Resolves both Free and Plus (`pro`) monthly illustration allowances from
 * `public.app_config` in a single query, with safe fallbacks.
 */
export async function getMonthlyImageLimits(
  admin: SupabaseClient,
): Promise<{ free: number; pro: number }> {
  try {
    const { data, error } = await admin
      .from('app_config')
      .select('plan_tier, value')
      .eq('key', 'monthly_image_limit')
      .in('plan_tier', ['default', 'free', 'pro']);

    if (error || !data || data.length === 0) {
      return { free: FALLBACK_FREE_IMAGE_LIMIT, pro: FALLBACK_PRO_IMAGE_LIMIT };
    }

    const rows = data as AppConfigRow[];
    const byTier = new Map<string, number>();
    for (const row of rows) {
      const parsed = parsePositiveInt(row.value);
      if (parsed !== null) {
        byTier.set(row.plan_tier, parsed);
      }
    }
    const defaultVal = byTier.get('default');
    return {
      free: byTier.get('free') ?? defaultVal ?? FALLBACK_FREE_IMAGE_LIMIT,
      pro: byTier.get('pro') ?? defaultVal ?? FALLBACK_PRO_IMAGE_LIMIT,
    };
  } catch {
    return { free: FALLBACK_FREE_IMAGE_LIMIT, pro: FALLBACK_PRO_IMAGE_LIMIT };
  }
}
