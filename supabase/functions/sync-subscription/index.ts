import { createClient } from 'jsr:@supabase/supabase-js@2';
import { getMonthlyImageLimits } from '../_shared/app_config.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  evaluateSyncSnapshot,
  extractSnapshotTimestampMs,
  isExistingRowActivePro,
} from './logic.ts';

/**
 * Verifies the signed-in parent's active RevenueCat entitlement directly with
 * RevenueCat's REST API and updates `public.subscriptions` + `public.usage_quotas`
 * immediately after a purchase or restore (so users don't wait for webhooks).
 */
Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  if (req.method !== 'POST') {
    return new Response(JSON.stringify({ error: 'Method not allowed' }), {
      status: 405,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const authHeader = req.headers.get('Authorization') ?? '';
  if (!authHeader.toLowerCase().startsWith('bearer ')) {
    return new Response(
      JSON.stringify({ error: 'Missing Authorization header' }),
      {
        status: 401,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return new Response(
      JSON.stringify({ error: 'Server environment is not configured' }),
      {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authHeader } },
  });
  const {
    data: { user },
    error: authErr,
  } = await userClient.auth.getUser();
  if (authErr || !user) {
    return new Response(
      JSON.stringify({ error: 'Invalid or expired authentication token' }),
      {
        status: 401,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  const rcSecretKey = Deno.env.get('REVENUECAT_SECRET_API_KEY')?.trim() ?? '';
  if (!rcSecretKey) {
    return new Response(
      JSON.stringify({
        synced: false,
        reason: 'revenuecat_server_key_not_configured',
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  }

  const entitlementId =
    Deno.env.get('REVENUECAT_ENTITLEMENT_ID')?.trim() || 'pro';

  // Capture request start time BEFORE contacting RevenueCat so a slow lookup
  // that races with a newer renewal webhook can never appear newer than it.
  const syncStartedAtMs = Date.now();

  const rcResp = await fetch(
    `https://api.revenuecat.com/v1/subscribers/${encodeURIComponent(user.id)}`,
    {
      headers: {
        Authorization: `Bearer ${rcSecretKey}`,
        Accept: 'application/json',
      },
    },
  );
  if (!rcResp.ok) {
    return new Response(
      JSON.stringify({
        error: `RevenueCat lookup failed (${rcResp.status})`,
      }),
      {
        status: 502,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  const rcJson = (await rcResp.json()) as {
    request_date_ms?: number | string;
    request_date?: string;
    subscriber?: {
      entitlements?: Record<
        string,
        {
          expires_date?: string | null;
          product_identifier?: string | null;
        }
      >;
      subscriptions?: Record<
        string,
        {
          expires_date?: string | null;
          unsubscribe_detected_at?: string | null;
          billing_issues_detected_at?: string | null;
          period_type?: string | null;
          store?: string | null;
        }
      >;
    };
  };

  const subscriber = rcJson.subscriber;
  const entitlement = subscriber?.entitlements?.[entitlementId];
  const productId = entitlement?.product_identifier ?? null;
  const subDetail = productId
    ? subscriber?.subscriptions?.[productId]
    : undefined;

  const expiresIso = entitlement?.expires_date ?? subDetail?.expires_date ?? null;
  const expiresMs = expiresIso ? Date.parse(expiresIso) : null;
  const isActive =
    entitlement !== undefined &&
    (expiresMs === null || (!Number.isNaN(expiresMs) && expiresMs > Date.now()));

  const willRenew = isActive && !subDetail?.unsubscribe_detected_at;
  let status = 'inactive';
  if (isActive) {
    if (subDetail?.billing_issues_detected_at) {
      status = 'grace_period';
    } else if ((subDetail?.period_type ?? '').toLowerCase() === 'trial') {
      status = 'trialing';
    } else {
      status = 'active';
    }
  } else if (expiresMs !== null && !Number.isNaN(expiresMs)) {
    status = 'expired';
  }

  const planTier = isActive ? 'pro' : 'free';
  const snapshotMs = extractSnapshotTimestampMs(rcJson, syncStartedAtMs);
  const snapshotAtIso = new Date(snapshotMs).toISOString();

  const admin = createClient(supabaseUrl, serviceRoleKey);
  const imageLimits = await getMonthlyImageLimits(admin);
  const targetLimit = isActive ? imageLimits.pro : imageLimits.free;
  const { data: existingSub, error: existingErr } = await admin
    .from('subscriptions')
    .select(
      'last_event_at, plan_tier, status, will_renew, current_period_ends_at',
    )
    .eq('parent_id', user.id)
    .maybeSingle();
  if (existingErr) {
    return new Response(JSON.stringify({ error: existingErr.message }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const decision = evaluateSyncSnapshot({
    existing: existingSub,
    snapshotMs,
    incomingPlanTier: planTier,
    incomingExpiresMs: expiresMs,
  });
  if (decision.action === 'stale') {
    const existingIsPro = isExistingRowActivePro(existingSub);
    return new Response(
      JSON.stringify({
        synced: false,
        ignored: 'stale_snapshot',
        reason: decision.reason,
        plan_tier: existingIsPro ? 'pro' : 'free',
        status: existingSub?.status ?? 'inactive',
        is_pro: existingIsPro,
        images_limit: existingIsPro ? imageLimits.pro : imageLimits.free,
        will_renew: Boolean(existingSub?.will_renew),
        current_period_ends_at: existingSub?.current_period_ends_at ?? null,
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  }

  const rowPayload = {
    plan_tier: planTier,
    status,
    entitlement_id: isActive ? entitlementId : null,
    product_id: productId,
    store: subDetail?.store ? subDetail.store.toLowerCase() : null,
    will_renew: willRenew,
    current_period_ends_at: expiresIso,
    revenuecat_app_user_id: user.id,
    last_event_at: snapshotAtIso,
    updated_at: new Date().toISOString(),
  };

  let applied = false;
  if (existingSub) {
    // Atomic timestamp guard: only overwrite if no newer webhook/sync landed concurrently.
    const { data: updatedRows, error: updateErr } = await admin
      .from('subscriptions')
      .update(rowPayload)
      .eq('parent_id', user.id)
      .or(`last_event_at.is.null,last_event_at.lte.${snapshotAtIso}`)
      .select('parent_id');
    if (updateErr) {
      return new Response(JSON.stringify({ error: updateErr.message }), {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      });
    }
    applied = Boolean(updatedRows && updatedRows.length > 0);
  } else {
    const { error: insertErr } = await admin
      .from('subscriptions')
      .insert({ parent_id: user.id, ...rowPayload });
    if (!insertErr) {
      applied = true;
    } else if (insertErr.code === '23505') {
      const { data: updatedRows, error: retryErr } = await admin
        .from('subscriptions')
        .update(rowPayload)
        .eq('parent_id', user.id)
        .or(`last_event_at.is.null,last_event_at.lte.${snapshotAtIso}`)
        .select('parent_id');
      if (retryErr) {
        return new Response(JSON.stringify({ error: retryErr.message }), {
          status: 500,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        });
      }
      applied = Boolean(updatedRows && updatedRows.length > 0);
    } else {
      return new Response(JSON.stringify({ error: insertErr.message }), {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      });
    }
  }

  if (!applied) {
    const { data: latestSub } = await admin
      .from('subscriptions')
      .select(
        'last_event_at, plan_tier, status, will_renew, current_period_ends_at',
      )
      .eq('parent_id', user.id)
      .maybeSingle();
    const latestIsPro = isExistingRowActivePro(latestSub);
    return new Response(
      JSON.stringify({
        synced: false,
        ignored: 'stale_snapshot',
        reason: 'concurrent_newer_event',
        plan_tier: latestIsPro ? 'pro' : 'free',
        status: latestSub?.status ?? 'inactive',
        is_pro: latestIsPro,
        images_limit: latestIsPro ? imageLimits.pro : imageLimits.free,
        will_renew: Boolean(latestSub?.will_renew),
        current_period_ends_at: latestSub?.current_period_ends_at ?? null,
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  }

  const period = new Date().toISOString().slice(0, 7);
  await admin.from('usage_quotas').upsert(
    {
      parent_id: user.id,
      period,
      images_limit: targetLimit,
    },
    { onConflict: 'parent_id,period' },
  );

  return new Response(
    JSON.stringify({
      synced: true,
      plan_tier: planTier,
      status,
      is_pro: isActive,
      images_limit: targetLimit,
      will_renew: willRenew,
      current_period_ends_at: expiresIso,
    }),
    { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
  );
});
