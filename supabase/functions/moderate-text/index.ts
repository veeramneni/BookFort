import {
  enforceRateLimit,
  HttpError,
  requireAuthorizedCaller,
} from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  checkModerationCache,
  evaluateTextSafety,
  scrubNicknames,
} from '../_shared/moderation.ts';

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const body = await req.json();
    const text = String(body.text ?? '');
    const ageBand = String(body.age_band ?? '8-10');
    const bookId = body.book_id ? String(body.book_id) : undefined;
    const subjectType =
      body.subject_type === 'character' || body.subject_type === 'helper'
        ? body.subject_type
        : 'page';
    const subjectId = body.subject_id ? String(body.subject_id) : undefined;

    const caller = await requireAuthorizedCaller(req, {
      bookId,
      requireBookAccess: Boolean(bookId),
    });

    // Check cross-isolate moderation cache before consuming rate-limit quota
    // so duplicate calls for the exact same text return immediately without
    // calling Vertex AI or tripping per-minute limits.
    let verdict = await checkModerationCache({
      text,
      ageBand,
      userId: caller.userId,
      nicknames: caller.nicknames,
      admin: caller.admin,
    });

    if (!verdict) {
      await enforceRateLimit(caller.admin, caller.userId, 'moderate-text');

      verdict = await evaluateTextSafety({
        text,
        ageBand,
        userId: caller.userId,
        nicknames: caller.nicknames,
        admin: caller.admin,
        subjectType,
        subjectId,
      });
    }

    // If moderating a persisted page row, record the server-verified status only if the
    // exact text and version still match atomically at update time so a concurrent edit
    // can never inherit an earlier draft's clean verdict.
    if (
      subjectType === 'page' && bookId && subjectId &&
      UUID_RE.test(bookId) && UUID_RE.test(subjectId)
    ) {
      const { data: dbPage, error: readErr } = await caller.admin
        .from('pages')
        .select('text, version')
        .eq('id', subjectId)
        .eq('book_id', bookId)
        .maybeSingle();
      if (readErr) {
        console.error('[moderate-text] failed to read page:', readErr.message);
      } else if (dbPage) {
        const dbText = String(dbPage.text ?? '');
        const sent = text.trim();
        const matches = sent === dbText.trim() ||
          sent === scrubNicknames(dbText, caller.nicknames).trim();
        if (matches) {
          let updateQuery = caller.admin
            .from('pages')
            .update({
              moderation_status: verdict.allowed ? 'clean' : 'flagged',
              updated_at: new Date().toISOString(),
            })
            .eq('id', subjectId)
            .eq('book_id', bookId)
            .eq('text', dbText);
          if (typeof dbPage.version === 'number') {
            updateQuery = updateQuery.eq('version', dbPage.version);
          }
          const { error: updateErr } = await updateQuery.select('id');
          if (updateErr) {
            console.error(
              '[moderate-text] failed to update page moderation status:',
              updateErr.message,
            );
          }
        }
      }
    }

    return new Response(JSON.stringify(verdict), {
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  } catch (err) {
    const status = err instanceof HttpError ? err.status : 503;
    const message = err instanceof Error ? err.message : String(err);
    console.error('[moderate-text] error:', status, message);
    const headers: Record<string, string> = {
      ...corsHeaders,
      'Content-Type': 'application/json',
    };
    if (err instanceof HttpError && err.retryAfterSeconds) {
      headers['Retry-After'] = String(Math.ceil(err.retryAfterSeconds));
    }
    return new Response(
      JSON.stringify({
        allowed: false,
        reason:
          status === 401 || status === 403 || status === 429
            ? message
            : 'Safety check is temporarily unavailable. Please try again in a moment.',
        categories: ['moderation_error'],
        error: message,
      }),
      {
        status,
        headers,
      },
    );
  }
});
