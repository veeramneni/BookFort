import { createClient, SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import { errorResponse, HttpError } from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  processCleanupJobs,
  removeStorageFolderStrict,
} from '../_shared/storage_cleanup.ts';

const AUDIO_BUCKET = 'book-audio';
const AUDIO_RETENTION_MS = 30 * 24 * 60 * 60 * 1000; // 30 days
const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function timingSafeEquals(a: string, b: string): boolean {
  if (!a || !b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

/**
 * Sweeps a single `book-audio` folder with full pagination, deleting objects
 * whose timestamp is older than `cutoffMs`. Throws on listing failures so
 * maintenance jobs never silently report HTTP 200 on Storage errors.
 */
async function sweepExpiredAudioInFolder(
  admin: SupabaseClient,
  folder: string,
  cutoffMs: number,
): Promise<{ removed: number; failedRemovals: number }> {
  let removed = 0;
  let failedRemovals = 0;
  let offset = 0;
  for (let page = 0; page < 100; page++) {
    const { data: entries, error } = await admin.storage
      .from(AUDIO_BUCKET)
      .list(folder, { limit: 100, offset });
    if (error) {
      throw new HttpError(500, `Failed to list ${AUDIO_BUCKET}/${folder}: ${error.message}`);
    }
    if (!entries || entries.length === 0) break;

    const expiredPaths: string[] = [];
    for (const entry of entries) {
      if (!entry.name || entry.name.includes('/')) continue;
      const ts = Date.parse(String(entry.updated_at ?? entry.created_at ?? ''));
      if (!Number.isNaN(ts) && ts < cutoffMs) {
        expiredPaths.push(`${folder}/${entry.name}`);
      }
    }

    if (expiredPaths.length > 0) {
      const { error: rmErr } = await admin.storage
        .from(AUDIO_BUCKET)
        .remove(expiredPaths);
      if (!rmErr) {
        removed += expiredPaths.length;
        offset = Math.max(0, offset + entries.length - expiredPaths.length);
      } else {
        failedRemovals += expiredPaths.length;
        console.warn(`[storage-maintenance] remove in ${folder} failed:`, rmErr.message);
        offset += entries.length;
      }
    } else {
      offset += entries.length;
    }

    if (entries.length < 100) break;
  }
  return { removed, failedRemovals };
}

/**
 * Scheduled maintenance Edge Function (invoked daily by Supabase Cron via
 * `public.invoke_storage_maintenance()` using `x-maintenance-secret` or
 * `Authorization: Bearer <SERVICE_ROLE_KEY>`):
 * 1. Prunes expired rows from `public.ai_rate_limits`.
 * 2. Retries due rows in `public.storage_cleanup_jobs`.
 * 3. Runs a paginated sweep across `book-audio` to remove orphaned book audio
 *    and cached narration older than 30 days (aborting immediately on any
 *    database lookup error so live books are never misclassified as orphans).
 */
Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    const maintenanceSecret = Deno.env.get('MAINTENANCE_SECRET') ?? '';
    if (!supabaseUrl || !serviceRoleKey) {
      throw new HttpError(500, 'Server environment is not configured');
    }

    const authHeader = req.headers.get('Authorization') ?? '';
    const bearer = authHeader.toLowerCase().startsWith('bearer ')
      ? authHeader.slice(7).trim()
      : '';
    const secretHeader = (req.headers.get('x-maintenance-secret') ?? '').trim();

    const authorized =
      timingSafeEquals(bearer, serviceRoleKey) ||
      (maintenanceSecret.length > 0 &&
        (timingSafeEquals(secretHeader, maintenanceSecret) ||
          timingSafeEquals(bearer, maintenanceSecret)));
    if (!authorized) {
      throw new HttpError(401, 'Unauthorized maintenance request');
    }

    const admin = createClient(supabaseUrl, serviceRoleKey);

    // 1. Prune expired AI rate-limit counters in batches.
    let rateLimitsPruned = 0;
    for (let round = 0; round < 10; round++) {
      const { data: pruned, error } = await admin.rpc(
        'prune_expired_ai_rate_limits',
        { p_batch_limit: 1000 },
      );
      if (error || typeof pruned !== 'number') {
        throw new HttpError(
          500,
          `Failed to prune expired rate limits: ${error?.message ?? 'unexpected response'}`,
        );
      }
      rateLimitsPruned += pruned;
      if (pruned < 1000) break;
    }

    // 1b. Prune expired moderation cache entries (best-effort if migration not yet applied).
    let moderationCachePruned = 0;
    for (let round = 0; round < 10; round++) {
      const { data: pruned, error } = await admin.rpc(
        'prune_expired_moderation_cache',
        { p_batch_limit: 1000 },
      );
      if (error || typeof pruned !== 'number') {
        console.warn(
          '[storage-maintenance] moderation cache prune skipped:',
          error?.message ?? 'unexpected response',
        );
        break;
      }
      moderationCachePruned += pruned;
      if (pruned < 1000) break;
    }

    // 2. Drain due durable book-deletion Storage cleanup jobs.
    const cleanup = await processCleanupJobs(admin, { limit: 50 });
    if (!cleanup.queueAvailable) {
      throw new HttpError(500, 'Failed to read storage_cleanup_jobs queue');
    }

    // 3. Paginated 30-day retention & orphan sweep across `book-audio`.
    const cutoffMs = Date.now() - AUDIO_RETENTION_MS;
    const sampleSweep = await sweepExpiredAudioInFolder(
      admin,
      'sample/audio',
      cutoffMs,
    );
    let expiredAudioRemoved = sampleSweep.removed;
    let failedAudioRemovals = sampleSweep.failedRemovals;
    let orphanBookAudioRemoved = 0;

    let bookOffset = 0;
    for (let page = 0; page < 100; page++) {
      const { data: bookDirs, error: listDirsErr } = await admin.storage
        .from(AUDIO_BUCKET)
        .list('books', { limit: 100, offset: bookOffset });
      if (listDirsErr) {
        throw new HttpError(
          500,
          `Failed to list ${AUDIO_BUCKET}/books: ${listDirsErr.message}`,
        );
      }
      if (!bookDirs || bookDirs.length === 0) break;

      const candidateIds = bookDirs
        .map((d) => d.name)
        .filter((name): name is string => Boolean(name && UUID_RE.test(name)));

      // Strictly verify DB lookup succeeded before classifying ANY book as an
      // orphan so a transient DB error can never delete narration for live books.
      const existingIds = new Set<string>();
      if (candidateIds.length > 0) {
        const { data: dbBooks, error: booksErr } = await admin
          .from('books')
          .select('id')
          .in('id', candidateIds);
        if (booksErr || !Array.isArray(dbBooks)) {
          throw new HttpError(
            500,
            `Aborting audio orphan sweep: books lookup failed (${booksErr?.message ?? 'null response'})`,
          );
        }
        for (const row of dbBooks) {
          if (row.id) existingIds.add(String(row.id));
        }
      }

      let removedDirsOnPage = 0;
      for (const bookId of candidateIds) {
        const audioFolder = `books/${bookId}/audio`;
        if (!existingIds.has(bookId)) {
          const res = await removeStorageFolderStrict(
            admin,
            AUDIO_BUCKET,
            audioFolder,
          );
          orphanBookAudioRemoved += res.removed;
          if (res.ok) {
            removedDirsOnPage++;
          } else {
            failedAudioRemovals++;
            console.warn('[storage-maintenance] orphan book cleanup failed:', res.error);
          }
        } else {
          const sweep = await sweepExpiredAudioInFolder(
            admin,
            audioFolder,
            cutoffMs,
          );
          expiredAudioRemoved += sweep.removed;
          failedAudioRemovals += sweep.failedRemovals;
        }
      }

      bookOffset = Math.max(0, bookOffset + bookDirs.length - removedDirsOnPage);
      if (bookDirs.length < 100) break;
    }

    const hadPartialFailure = cleanup.failed > 0 || failedAudioRemovals > 0;
    return new Response(
      JSON.stringify({
        ok: !hadPartialFailure,
        rate_limits_pruned: rateLimitsPruned,
        moderation_cache_pruned: moderationCachePruned,
        cleanup_jobs_completed: cleanup.completed,
        cleanup_jobs_failed: cleanup.failed,
        cleanup_removed_images: cleanup.removedImages,
        cleanup_removed_audio: cleanup.removedAudio,
        expired_audio_removed: expiredAudioRemoved,
        orphan_book_audio_removed: orphanBookAudioRemoved,
        failed_audio_removals: failedAudioRemovals,
      }),
      {
        status: hadPartialFailure ? 500 : 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  } catch (err) {
    return errorResponse(err);
  }
});
