import { SupabaseClient } from 'jsr:@supabase/supabase-js@2';

export interface FolderRemoveResult {
  ok: boolean;
  removed: number;
  error?: string;
}

/**
 * Deletes every object directly under `folder` in `bucket` via the Storage API,
 * paginating in batches of 100 until empty. Never silently ignores list/remove
 * errors so durable retry queues keep failing jobs for retry.
 */
export async function removeStorageFolderStrict(
  admin: SupabaseClient,
  bucket: string,
  folder: string,
): Promise<FolderRemoveResult> {
  let removed = 0;
  for (let round = 0; round < 200; round++) {
    const { data: files, error: listErr } = await admin.storage
      .from(bucket)
      .list(folder, { limit: 100, offset: 0 });
    if (listErr) {
      return {
        ok: false,
        removed,
        error: `list ${bucket}/${folder}: ${listErr.message}`,
      };
    }
    if (!files || files.length === 0) {
      return { ok: true, removed };
    }

    const paths = files
      .map((f) => f.name)
      .filter((name): name is string => Boolean(name && !name.includes('/')))
      .map((name) => `${folder}/${name}`);
    if (paths.length === 0) {
      return { ok: true, removed };
    }

    const { error: rmErr } = await admin.storage.from(bucket).remove(paths);
    if (rmErr) {
      return {
        ok: false,
        removed,
        error: `remove ${bucket}/${folder}: ${rmErr.message}`,
      };
    }
    removed += paths.length;
    if (files.length < 100) {
      return { ok: true, removed };
    }
  }
  return {
    ok: false,
    removed,
    error: `exceeded pagination safety cap for ${bucket}/${folder}`,
  };
}

export interface CleanupJobSummary {
  queueAvailable: boolean;
  completed: number;
  failed: number;
  removedImages: number;
  removedAudio: number;
}

interface CleanupJobRow {
  id: string;
  book_id: string;
  bucket: string;
  prefix: string;
  attempts: number;
}

/**
 * Processes durable rows in `public.storage_cleanup_jobs` (either for a single
 * `bookId` or a batch of due retries). Deletes a job row ONLY when Storage
 * removal succeeds cleanly; otherwise increments `attempts` and schedules
 * exponential backoff.
 */
export async function processCleanupJobs(
  admin: SupabaseClient,
  opts: { bookId?: string; limit?: number } = {},
): Promise<CleanupJobSummary> {
  const limit = opts.limit ?? 20;
  let query = admin
    .from('storage_cleanup_jobs')
    .select('id, book_id, bucket, prefix, attempts')
    .order('created_at', { ascending: true })
    .limit(limit);

  if (opts.bookId) {
    query = query.eq('book_id', opts.bookId);
  } else {
    query = query.lte('next_retry_at', new Date().toISOString());
  }

  const { data: rows, error: readErr } = await query;
  if (readErr) {
    console.warn('[storage-cleanup] queue read failed:', readErr.message);
    return {
      queueAvailable: false,
      completed: 0,
      failed: 0,
      removedImages: 0,
      removedAudio: 0,
    };
  }

  let completed = 0;
  let failed = 0;
  let removedImages = 0;
  let removedAudio = 0;

  for (const job of (rows ?? []) as CleanupJobRow[]) {
    const res = await removeStorageFolderStrict(admin, job.bucket, job.prefix);
    if (job.bucket === 'book-images') removedImages += res.removed;
    if (job.bucket === 'book-audio') removedAudio += res.removed;

    if (res.ok) {
      const { error: delErr } = await admin
        .from('storage_cleanup_jobs')
        .delete()
        .eq('id', job.id);
      if (delErr) {
        console.warn('[storage-cleanup] job delete error:', delErr.message);
      }
      completed++;
    } else {
      failed++;
      const nextAttempts = (job.attempts ?? 0) + 1;
      const backoffMinutes = Math.min(60, Math.pow(2, Math.min(nextAttempts, 6)));
      const nextRetryAt = new Date(
        Date.now() + backoffMinutes * 60 * 1000,
      ).toISOString();
      await admin
        .from('storage_cleanup_jobs')
        .update({
          attempts: nextAttempts,
          last_error: (res.error ?? 'Unknown storage cleanup error').slice(0, 500),
          next_retry_at: nextRetryAt,
        })
        .eq('id', job.id);
    }
  }

  return {
    queueAvailable: true,
    completed,
    failed,
    removedImages,
    removedAudio,
  };
}
