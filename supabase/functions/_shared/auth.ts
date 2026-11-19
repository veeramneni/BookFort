import { createClient, SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import { corsHeaders } from './cors.ts';

export class HttpError extends Error {
  constructor(
    public readonly status: number,
    message: string,
  ) {
    super(message);
    this.name = 'HttpError';
  }
}

const SAFE_ID_RE = /^[A-Za-z0-9_-]{1,64}$/;
const SAFE_FILE_RE = /^[A-Za-z0-9_-]{1,96}\.(?:png|jpg|jpeg|webp)$/;

export function sanitizeId(raw: unknown, label: string): string {
  const value = String(raw ?? '').trim();
  if (!SAFE_ID_RE.test(value)) {
    throw new HttpError(400, `Invalid ${label}`);
  }
  return value;
}

export function assertBookScopedStoragePath(
  bookId: string,
  storagePath: string,
  allowedFolder?: 'characters' | 'pages',
): string {
  const safeBookId = sanitizeId(bookId, 'book_id');
  const trimmed = String(storagePath ?? '').trim();
  if (
    !trimmed ||
    trimmed.includes('..') ||
    trimmed.includes('\\') ||
    trimmed.includes('//') ||
    trimmed.startsWith('/')
  ) {
    throw new HttpError(403, 'Invalid storage path');
  }
  const parts = trimmed.split('/');
  if (parts.length !== 4 || parts[0] !== 'books' || parts[1] !== safeBookId) {
    throw new HttpError(403, 'Storage path does not belong to the requested book');
  }
  const folder = parts[2];
  if (allowedFolder ? folder !== allowedFolder : folder !== 'characters' && folder !== 'pages') {
    throw new HttpError(403, 'Disallowed storage folder');
  }
  if (!SAFE_FILE_RE.test(parts[3])) {
    throw new HttpError(403, 'Invalid storage object filename');
  }
  return trimmed;
}

export interface AuthorizedCaller {
  userId: string;
  childIds: string[];
  nicknames: string[];
  admin: SupabaseClient;
  userClient: SupabaseClient;
}

export interface AuthGuardOptions {
  bookId?: string;
  requireBookAccess?: boolean;
  requiredScope?: string;
  quotaCost?: number;
}

export async function requireAuthorizedCaller(
  req: Request,
  opts: AuthGuardOptions = {},
): Promise<AuthorizedCaller> {
  const authHeader = req.headers.get('Authorization') ?? '';
  if (!authHeader.toLowerCase().startsWith('bearer ')) {
    throw new HttpError(401, 'Missing or invalid Authorization header');
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    throw new HttpError(500, 'Server auth environment is not configured');
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authHeader } },
  });
  const {
    data: { user },
    error: authError,
  } = await userClient.auth.getUser();
  if (authError || !user) {
    throw new HttpError(401, 'Invalid or expired authentication token');
  }

  const admin = createClient(supabaseUrl, serviceRoleKey);

  // 1. Check server-owned parental consent record & status.
  const { data: parent, error: parentErr } = await admin
    .from('parents')
    .select('id, consent_status')
    .eq('id', user.id)
    .maybeSingle();
  if (parentErr || !parent || parent.consent_status !== 'verified') {
    throw new HttpError(
      403,
      'Verified parental consent is required before using AI features',
    );
  }

  const requiredScope = opts.requiredScope ?? 'ai_processing';
  const { data: consentRows, error: consentErr } = await admin
    .from('consent_records')
    .select('id, scopes, verified_at, revoked_at')
    .eq('parent_id', user.id)
    .not('verified_at', 'is', null)
    .is('revoked_at', null);
  if (
    consentErr ||
    !consentRows ||
    !consentRows.some(
      (r) => Array.isArray(r.scopes) && r.scopes.includes(requiredScope),
    )
  ) {
    throw new HttpError(
      403,
      `Active verified consent record for scope "${requiredScope}" is required`,
    );
  }

  // 2. Load the caller's active child profiles (also used for server-side nickname scrubbing).
  const { data: childrenRows, error: childrenErr } = await admin
    .from('children')
    .select('id, nickname')
    .eq('parent_id', user.id)
    .is('deleted_at', null);
  if (childrenErr) {
    throw new HttpError(500, 'Could not verify family child profiles');
  }
  const childIds = (childrenRows ?? []).map((c) => String(c.id));
  const nicknames = (childrenRows ?? [])
    .map((c) => String(c.nickname ?? '').trim())
    .filter((n) => n.length > 0);

  // 3. Verify book membership when bookId is supplied or required.
  if (opts.requireBookAccess || opts.bookId) {
    const safeBookId = sanitizeId(opts.bookId, 'book_id');
    if (childIds.length === 0) {
      throw new HttpError(403, 'No active child profile has access to this book');
    }
    const { data: memberRows, error: memberErr } = await admin
      .from('book_members')
      .select('book_id, child_id')
      .eq('book_id', safeBookId)
      .in('child_id', childIds);
    if (memberErr || !memberRows || memberRows.length === 0) {
      throw new HttpError(403, 'You do not have access to this book');
    }

    // Also include co-author nicknames so all authors on the book are scrubbed.
    const { data: allMemberRows } = await admin
      .from('book_members')
      .select('child_id')
      .eq('book_id', safeBookId);
    const allMemberIds = (allMemberRows ?? []).map((m) => String(m.child_id));
    if (allMemberIds.length > 0) {
      const { data: coauthorRows } = await admin
        .from('children')
        .select('nickname')
        .in('id', allMemberIds);
      for (const row of coauthorRows ?? []) {
        const nick = String(row.nickname ?? '').trim();
        if (nick && !nicknames.includes(nick)) {
          nicknames.push(nick);
        }
      }
    }
  }

  // 4. Enforce and consume usage quota when requested.
  if (opts.quotaCost && opts.quotaCost > 0) {
    await consumeUsageQuota(admin, user.id, opts.quotaCost);
  }

  return {
    userId: user.id,
    childIds,
    nicknames,
    admin,
    userClient,
  };
}

async function consumeUsageQuota(
  admin: SupabaseClient,
  parentId: string,
  cost: number,
): Promise<void> {
  const { data: allowed, error: rpcErr } = await admin.rpc(
    'consume_usage_quota',
    {
      p_parent_id: parentId,
      p_cost: cost,
    },
  );
  if (!rpcErr && typeof allowed === 'boolean') {
    if (!allowed) {
      throw new HttpError(
        429,
        'Monthly AI generation quota reached for this family account',
      );
    }
    return;
  }

  // Fallback check if the RPC has not been migrated yet.
  const period = new Date().toISOString().slice(0, 7);
  const { data: existing, error: selectErr } = await admin
    .from('usage_quotas')
    .select('images_used, images_limit')
    .eq('parent_id', parentId)
    .eq('period', period)
    .maybeSingle();
  if (selectErr) {
    throw new HttpError(500, 'Failed to verify usage quota');
  }
  const used = existing?.images_used ?? 0;
  const limit = existing?.images_limit ?? 60;
  if (used + cost > limit) {
    throw new HttpError(
      429,
      'Monthly AI generation quota reached for this family account',
    );
  }
  const { error: upsertErr } = await admin.from('usage_quotas').upsert(
    {
      parent_id: parentId,
      period,
      images_used: used + cost,
      images_limit: limit,
    },
    { onConflict: 'parent_id,period' },
  );
  if (upsertErr) {
    throw new HttpError(500, 'Failed to update usage quota');
  }
}

export function errorResponse(err: unknown, extra: Record<string, unknown> = {}): Response {
  const status = err instanceof HttpError ? err.status : 400;
  const message = err instanceof Error ? err.message : String(err);
  return new Response(
    JSON.stringify({ error: message, ...extra }),
    {
      status,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    },
  );
}
