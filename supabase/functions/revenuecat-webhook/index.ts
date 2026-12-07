import { createClient } from 'jsr:@supabase/supabase-js@2';
import { getMonthlyImageLimits } from '../_shared/app_config.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  evaluateIncomingEvent,
  extractEventTimestampMs,
  isTestStoreEvent,
  parseEpochMs,
  resolveStateFromEvent,
} from './logic.ts';

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function constantTimeEquals(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

function normalizeStore(raw: unknown): string | null {
  const s = String(raw ?? '').trim().toLowerCase();
  return s.length > 0 ? s : null;
}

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

  const webhookSecret = Deno.env.get('REVENUECAT_WEBHOOK_SECRET') ?? '';
  if (!webhookSecret) {
    return new Response(
      JSON.stringify({ error: 'REVENUECAT_WEBHOOK_SECRET is not configured' }),
      {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  const authHeader = req.headers.get('Authorization') ?? '';
  const expectedBearer = `Bearer ${webhookSecret}`;
  if (
    !constantTimeEquals(authHeader, expectedBearer) &&
    !constantTimeEquals(authHeader, webhookSecret)
  ) {
    return new Response(JSON.stringify({ error: 'Unauthorized' }), {
      status: 401,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!supabaseUrl || !serviceRoleKey) {
    return new Response(
      JSON.stringify({ error: 'Server environment is not configured' }),
      {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  const targetEntitlement =
    Deno.env.get('REVENUECAT_ENTITLEMENT_ID')?.trim() || 'pro';

  let payload: Record<string, unknown>;
  try {
    payload = (await req.json()) as Record<string, unknown>;
  } catch {
    return new Response(JSON.stringify({ error: 'Invalid JSON payload' }), {
      status: 400,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const event = (payload.event ?? payload) as Record<string, unknown>;
  const eventType = String(event.type ?? '').toUpperCase();
  if (eventType === 'TEST') {
    return new Response(JSON.stringify({ ok: true, test: true }), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  if (isTestStoreEvent(event)) {
    return new Response(JSON.stringify({ ok: true, ignored: 'test_store' }), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const appUserId = String(event.app_user_id ?? '').trim();
  if (!UUID_RE.test(appUserId)) {
    return new Response(
      JSON.stringify({ ok: true, ignored: 'non_uuid_app_user_id' }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  }

  const admin = createClient(supabaseUrl, serviceRoleKey);

  // Confirm parent row exists so unknown/deleted test accounts do not cause webhook retries.
  const { data: parent } = await admin
    .from('parents')
    .select('id')
    .eq('id', appUserId)
    .maybeSingle();
  if (!parent) {
    return new Response(
      JSON.stringify({ ok: true, ignored: 'parent_not_found' }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  }

  const eventId = String(event.id ?? '').trim() || null;
  const eventTimestampMs = extractEventTimestampMs(event);
  const incomingEventAt = new Date(eventTimestampMs).toISOString();
  const expiresAtMs = parseEpochMs(event.expiration_at_ms);

  const { data: existing, error: existingErr } = await admin
    .from('subscriptions')
    .select(
      'last_event_id, last_event_at, plan_tier, status, current_period_ends_at',
    )
    .eq('parent_id', appUserId)
    .maybeSingle();
  if (existingErr) {
    return new Response(JSON.stringify({ error: existingErr.message }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const decision = evaluateIncomingEvent({
    existing,
    eventId,
    eventType,
    eventTimestampMs,
    expiresAtMs,
  });
  if (decision.action === 'deduplicated') {
    return new Response(JSON.stringify({ ok: true, deduplicated: true }), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }
  if (decision.action === 'stale') {
    return new Response(
      JSON.stringify({
        ok: true,
        ignored: 'stale_event',
        reason: decision.reason,
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  }

  const entitlementIds = Array.isArray(event.entitlement_ids)
    ? event.entitlement_ids.map((e) => String(e))
    : event.entitlement_id
    ? [String(event.entitlement_id)]
    : [];
  const hasTargetEntitlement =
    entitlementIds.length === 0 || entitlementIds.includes(targetEntitlement);

  const periodType = String(event.period_type ?? '').toUpperCase();
  const resolved = resolveStateFromEvent(
    eventType,
    periodType,
    expiresAtMs,
    hasTargetEntitlement,
  );

  const currentPeriodEndsAt = expiresAtMs
    ? new Date(expiresAtMs).toISOString()
    : null;

  const rowPayload = {
    plan_tier: resolved.planTier,
    status: resolved.status,
    entitlement_id: hasTargetEntitlement ? targetEntitlement : null,
    product_id: event.product_id ? String(event.product_id) : null,
    store: normalizeStore(event.store),
    will_renew: resolved.willRenew,
    current_period_ends_at: currentPeriodEndsAt,
    revenuecat_app_user_id: appUserId,
    last_event_id: eventId,
    last_event_at: incomingEventAt,
    updated_at: new Date().toISOString(),
  };

  let applied = false;
  if (existing) {
    // Atomic timestamp guard: only overwrite if no newer event landed concurrently.
    const { data: updatedRows, error: updateErr } = await admin
      .from('subscriptions')
      .update(rowPayload)
      .eq('parent_id', appUserId)
      .or(`last_event_at.is.null,last_event_at.lte.${incomingEventAt}`)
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
      .insert({ parent_id: appUserId, ...rowPayload });
    if (!insertErr) {
      applied = true;
    } else if (insertErr.code === '23505') {
      // Another webhook inserted the row concurrently; apply only if our event is >= theirs.
      const { data: updatedRows, error: retryErr } = await admin
        .from('subscriptions')
        .update(rowPayload)
        .eq('parent_id', appUserId)
        .or(`last_event_at.is.null,last_event_at.lte.${incomingEventAt}`)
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
    return new Response(
      JSON.stringify({
        ok: true,
        ignored: 'stale_event',
        reason: 'concurrent_newer_event',
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  }

  // Sync current month's usage_quotas limit immediately so upgrades unlock right away.
  const period = new Date().toISOString().slice(0, 7);
  const imageLimits = await getMonthlyImageLimits(admin);
  const targetLimit =
    resolved.planTier === 'pro' ? imageLimits.pro : imageLimits.free;
  await admin.from('usage_quotas').upsert(
    {
      parent_id: appUserId,
      period,
      images_limit: targetLimit,
    },
    { onConflict: 'parent_id,period' },
  );

  return new Response(
    JSON.stringify({
      ok: true,
      parent_id: appUserId,
      plan_tier: resolved.planTier,
      status: resolved.status,
      images_limit: targetLimit,
    }),
    { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
  );
});
