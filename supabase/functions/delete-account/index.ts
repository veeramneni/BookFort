import { createClient } from 'jsr:@supabase/supabase-js@2';
import {
  AppleRevokeError,
  revokeAppleAuthorization,
} from '../_shared/apple_revoke.ts';
import { errorResponse, HttpError } from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  processCleanupJobs,
  removeStorageFolderStrict,
} from '../_shared/storage_cleanup.ts';

/**
 * Permanently deletes the authenticated parent's account and all family data:
 * 1. Read-only lookup of owned book IDs so Storage cleanup can be drained
 *    immediately after deletion succeeds (zero mutations yet).
 * 2. If the user has a linked Sign in with Apple identity, verifies that the
 *    Apple credential cryptographically matches the linked Apple `sub` and
 *    revokes it via `https://appleid.apple.com/auth/revoke` (or honors Apple's
 *    TN3194 manual fallback when `allow_manual_apple_revoke: true`).
 * 3. Calls `admin.auth.admin.deleteUser(user.id)`. Inside GoTrue's single
 *    Postgres transaction, cascading `DELETE` on `public.parents` fires the
 *    `trg_cleanup_parent_before_delete` trigger, which atomically detaches
 *    co-author memberships, deletes owned books (enqueuing durable
 *    `storage_cleanup_jobs`), and removes any remaining child-authored rows
 *    together with the `auth.users` deletion. If Auth deletion fails, Postgres
 *    rolls back everything so no account is ever left partially deleted.
 * 4. Immediately drains Storage cleanup for every deleted book (backed by the
 *    durable `storage_cleanup_jobs` queue + `storage-maintenance` retry sweep).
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

  try {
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

    let body: Record<string, unknown> = {};
    try {
      const raw = await req.text();
      if (raw.trim().length > 0) {
        const parsed = JSON.parse(raw);
        if (parsed && typeof parsed === 'object') {
          body = parsed as Record<string, unknown>;
        }
      }
    } catch {
      throw new HttpError(400, 'Invalid JSON request body');
    }

    // Authenticate caller without requiring active AI consent so parents who
    // revoked consent (or haven't completed onboarding) can always delete
    // their account.
    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authHeader } },
    });
    const {
      data: { user },
      error: authErr,
    } = await userClient.auth.getUser();
    if (authErr || !user) {
      throw new HttpError(401, 'Invalid or expired authentication token');
    }

    const admin = createClient(supabaseUrl, serviceRoleKey);

    // 1. Read-only lookup of owned book IDs so we can immediately drain their
    //    `storage_cleanup_jobs` after Auth deletion commits. Zero writes here.
    const ownedBookIds: string[] = [];
    const { data: myChildren, error: childrenErr } = await admin
      .from('children')
      .select('id')
      .eq('parent_id', user.id);
    if (childrenErr) {
      throw new HttpError(
        500,
        `Could not load family profiles: ${childrenErr.message}`,
      );
    }
    const myChildIds = (myChildren ?? []).map((c) => String(c.id));
    if (myChildIds.length > 0) {
      const { data: ownerRows, error: ownerErr } = await admin
        .from('book_members')
        .select('book_id')
        .eq('role', 'owner')
        .in('child_id', myChildIds);
      if (ownerErr) {
        throw new HttpError(
          500,
          `Could not load family books: ${ownerErr.message}`,
        );
      }
      const uniqueIds = new Set<string>();
      for (const row of ownerRows ?? []) {
        if (row.book_id) uniqueIds.add(String(row.book_id));
      }
      ownedBookIds.push(...uniqueIds);
    }

    // 2. If this account has a Sign in with Apple identity, verify that the
    //    supplied Apple credential belongs to the exact linked Apple `sub` and
    //    revoke it before deleting the account (or honor TN3194 manual fallback).
    const appleIdentity = Array.isArray(user.identities)
      ? user.identities.find((id) => id.provider === 'apple')
      : undefined;
    const hasAppleIdentity =
      user.app_metadata?.provider === 'apple' || Boolean(appleIdentity);
    const expectedAppleSub =
      (typeof appleIdentity?.identity_data?.sub === 'string' &&
        appleIdentity.identity_data.sub.trim()) ||
      (typeof appleIdentity?.id === 'string' && appleIdentity.id.trim()) ||
      null;

    let appleRevoked = false;
    let appleManualRevokeRequired = false;
    if (hasAppleIdentity) {
      const appleAuthCode =
        typeof body.apple_authorization_code === 'string'
          ? body.apple_authorization_code
          : null;
      const allowManualFallback = body.allow_manual_apple_revoke === true;
      const revokeRes = await revokeAppleAuthorization({
        authorizationCode: appleAuthCode,
        expectedAppleSub,
        allowManualFallback,
      });
      appleRevoked = revokeRes.revoked;
      appleManualRevokeRequired = revokeRes.manualRevokeRequired;
    }

    // 3. Delete the Supabase Auth user. Inside this single Postgres
    //    transaction, cascading DELETE to `public.parents` fires
    //    `trg_cleanup_parent_before_delete`, which atomically detaches
    //    co-authors, deletes owned books (enqueuing `storage_cleanup_jobs`),
    //    and clears any `ON DELETE RESTRICT` rows before `children` cascades.
    //    If anything fails, Postgres rolls back everything cleanly.
    const { error: deleteUserErr } = await admin.auth.admin.deleteUser(user.id);
    if (deleteUserErr) {
      throw new HttpError(
        500,
        `Failed to delete account: ${deleteUserErr.message}`,
      );
    }

    // 4. Immediately drain Storage cleanup for every deleted book (backed by
    //    durable `storage_cleanup_jobs` + `storage-maintenance` retry sweep).
    let removedImages = 0;
    let removedAudio = 0;
    let cleanupPending = false;

    for (const bookId of ownedBookIds) {
      const summary = await processCleanupJobs(admin, { bookId, limit: 10 });
      removedImages += summary.removedImages;
      removedAudio += summary.removedAudio;
      if (summary.failed > 0) cleanupPending = true;

      if (
        !summary.queueAvailable ||
        (summary.completed === 0 && summary.failed === 0)
      ) {
        const [pagesRes, charsRes, audioRes] = await Promise.all([
          removeStorageFolderStrict(
            admin,
            'book-images',
            `books/${bookId}/pages`,
          ),
          removeStorageFolderStrict(
            admin,
            'book-images',
            `books/${bookId}/characters`,
          ),
          removeStorageFolderStrict(
            admin,
            'book-audio',
            `books/${bookId}/audio`,
          ),
        ]);
        removedImages += pagesRes.removed + charsRes.removed;
        removedAudio += audioRes.removed;
        if (!pagesRes.ok || !charsRes.ok || !audioRes.ok) {
          cleanupPending = true;
        }
      }
    }

    return new Response(
      JSON.stringify({
        deleted: true,
        apple_revoked: appleRevoked,
        apple_manual_revoke_required: appleManualRevokeRequired,
        deleted_books: ownedBookIds.length,
        media_cleanup_pending: cleanupPending,
        removed_images: removedImages,
        removed_audio: removedAudio,
      }),
      {
        status: cleanupPending ? 202 : 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  } catch (err) {
    if (err instanceof AppleRevokeError) {
      return errorResponse(err, { code: err.code });
    }
    return errorResponse(err);
  }
});
