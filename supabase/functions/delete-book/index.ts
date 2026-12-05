import { createClient } from 'jsr:@supabase/supabase-js@2';
import { errorResponse, HttpError, sanitizeId } from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  processCleanupJobs,
  removeStorageFolderStrict,
} from '../_shared/storage_cleanup.ts';

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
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

    const body = await req.json();
    const bookId = sanitizeId(body.book_id, 'book_id');
    if (!UUID_RE.test(bookId)) {
      throw new HttpError(400, 'Invalid book_id');
    }

    // Authenticate caller without requiring active AI consent so parents who
    // revoked consent can still delete their family's books and stored media.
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

    // Verify caller owns the book (matches `books_delete_owner` RLS policy).
    const { data: myChildren, error: childrenErr } = await admin
      .from('children')
      .select('id')
      .eq('parent_id', user.id);
    if (childrenErr) {
      throw new HttpError(500, 'Could not verify family child profiles');
    }
    const myChildIds = (myChildren ?? []).map((c) => String(c.id));
    if (myChildIds.length === 0) {
      throw new HttpError(403, 'Only the book owner can delete this book');
    }

    const { data: ownerRows, error: memberErr } = await admin
      .from('book_members')
      .select('book_id')
      .eq('book_id', bookId)
      .eq('role', 'owner')
      .in('child_id', myChildIds)
      .limit(1);
    if (memberErr || !ownerRows || ownerRows.length === 0) {
      throw new HttpError(403, 'Only the book owner can delete this book');
    }

    // Delete the book row first: the BEFORE DELETE trigger atomically enqueues
    // durable `storage_cleanup_jobs` in the same transaction, and any in-flight
    // narration/illustration request sees the book no longer exists before upload.
    const { error: deleteErr } = await admin
      .from('books')
      .delete()
      .eq('id', bookId);
    if (deleteErr) {
      throw new HttpError(500, `Failed to delete book: ${deleteErr.message}`);
    }

    // Immediately drain this book's queued cleanup jobs (falling back to direct
    // strict folder deletion if the cleanup queue migration is not applied yet).
    const summary = await processCleanupJobs(admin, { bookId, limit: 10 });
    let removedImages = summary.removedImages;
    let removedAudio = summary.removedAudio;
    let cleanupPending = summary.failed > 0;

    if (!summary.queueAvailable || (summary.completed === 0 && summary.failed === 0)) {
      const [pagesRes, charsRes, audioRes] = await Promise.all([
        removeStorageFolderStrict(admin, 'book-images', `books/${bookId}/pages`),
        removeStorageFolderStrict(admin, 'book-images', `books/${bookId}/characters`),
        removeStorageFolderStrict(admin, 'book-audio', `books/${bookId}/audio`),
      ]);
      removedImages += pagesRes.removed + charsRes.removed;
      removedAudio += audioRes.removed;
      cleanupPending = cleanupPending || !pagesRes.ok || !charsRes.ok || !audioRes.ok;
    }

    // Opportunistically retry a few previously failed cleanup jobs from other books.
    if (summary.queueAvailable) {
      await processCleanupJobs(admin, { limit: 5 }).catch(() => {});
    }

    return new Response(
      JSON.stringify({
        deleted: true,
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
    return errorResponse(err);
  }
});
