import {
  enforceRateLimit,
  errorResponse,
  HttpError,
  requireAuthorizedCaller,
  sanitizeId,
} from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  assertSafeAndModeratedText,
  sha256Hex,
  verifyModerationToken,
} from '../_shared/moderation.ts';
import { getVertexTtsModel, vertexGenerateSpeech } from '../_shared/vertex.ts';

const SAMPLE_BOOK_ID = 'sample-moon-dragon';
const AUDIO_BUCKET = 'book-audio';
const VOICE_NAME = 'Puck';
const AUDIO_RETENTION_MS = 30 * 24 * 60 * 60 * 1000; // 30 days

function bytesToBase64(bytes: Uint8Array): string {
  const chunkSize = 0x8000;
  const chunks: string[] = [];
  for (let i = 0; i < bytes.length; i += chunkSize) {
    const slice = bytes.subarray(i, Math.min(i + chunkSize, bytes.length));
    chunks.push(String.fromCharCode(...slice));
  }
  return btoa(chunks.join(''));
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const body = await req.json();
    const bookId = sanitizeId(body.book_id, 'book_id');
    const isSampleBook = bookId === SAMPLE_BOOK_ID;
    const pageId = body.page_id
      ? sanitizeId(body.page_id, 'page_id')
      : undefined;
    const ageBand = String(body.age_band ?? '8-10');
    const rawText = String(body.text ?? '');
    const moderationToken = body.moderation_token
      ? String(body.moderation_token)
      : undefined;
    const expectedTextHash = body.text_hash
      ? String(body.text_hash)
      : undefined;

    if (!rawText.trim()) {
      throw new HttpError(400, 'Empty text');
    }
    if (rawText.length > 2000) {
      throw new HttpError(422, 'This page is too long to read aloud.');
    }

    // 1. Authenticate caller, verify parental consent, and check book membership
    //    (the bundled sample book is readable by any authenticated, consented family).
    const caller = await requireAuthorizedCaller(req, {
      bookId: isSampleBook ? undefined : bookId,
      requireBookAccess: !isSampleBook,
    });

    // 2. Reuse a valid moderation pass, or rate-limit and moderate this text before audio.
    if (expectedTextHash) {
      const actualHash = await sha256Hex(rawText);
      if (actualHash !== expectedTextHash) {
        throw new HttpError(
          422,
          'Page text changed after moderation; please re-check before narration',
        );
      }
    }

    const hasValidToken = moderationToken
      ? await verifyModerationToken({
          token: moderationToken,
          userId: caller.userId,
          exactText: rawText,
          ageBand,
        })
      : false;
    if (!hasValidToken) {
      // Prevent unmoderated-text loops from bypassing moderation rate limits.
      await enforceRateLimit(caller.admin, caller.userId, 'moderate-text');
    }

    const safeText = await assertSafeAndModeratedText({
      text: rawText,
      ageBand,
      userId: caller.userId,
      nicknames: caller.nicknames,
      moderationToken,
      admin: caller.admin,
      subjectType: 'page',
      subjectId: pageId,
    });

    // 3. Check private server-side audio cache first. Cache hits skip Vertex TTS
    //    and do not spend the family's narration rate limit.
    const ttsModel = getVertexTtsModel();
    const audioHash = await sha256Hex(`v2:${ttsModel}:${VOICE_NAME}:${safeText}`);
    const folder = isSampleBook ? 'sample/audio' : `books/${bookId}/audio`;
    const fileName = !isSampleBook && pageId
      ? `${pageId}-${audioHash.slice(0, 24)}.wav`
      : `${audioHash}.wav`;
    const cachePath = `${folder}/${fileName}`;

    try {
      const { data: cachedBlob, error: downloadErr } = await caller.admin.storage
        .from(AUDIO_BUCKET)
        .download(cachePath);
      if (!downloadErr && cachedBlob) {
        const cachedBytes = new Uint8Array(await cachedBlob.arrayBuffer());
        if (cachedBytes.byteLength > 0) {
          return new Response(
            JSON.stringify({
              audio_base64: bytesToBase64(cachedBytes),
              audio_unavailable: false,
              mime_type: 'audio/wav',
              cached: true,
            }),
            { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
          );
        }
      }
    } catch (cacheReadErr) {
      console.warn(
        '[page-narrate] audio cache lookup skipped:',
        cacheReadErr instanceof Error
          ? cacheReadErr.message
          : String(cacheReadErr),
      );
    }

    // 4. Cache miss: enforce per-parent burst + daily narration rate limit
    //    before invoking Vertex TTS.
    await enforceRateLimit(caller.admin, caller.userId, 'page-narrate');

    let base64Wav: string | null = null;
    let wavBytes: Uint8Array | null = null;
    try {
      ({ wavBytes, base64Wav } = await vertexGenerateSpeech({
        text: safeText,
        voiceName: VOICE_NAME,
      }));
    } catch (ttsErr) {
      // Approval succeeded. The client can safely use platform speech.
      console.warn(
        'Vertex narration unavailable:',
        ttsErr instanceof Error ? ttsErr.message : String(ttsErr),
      );
    }

    // 5. Persist generated audio in the private `book-audio` bucket and prune
    //    earlier narration versions for this page plus files past the 30-day TTL.
    //    Verify the book still exists both before AND after upload so an
    //    in-flight narration cannot leave an orphaned object if the book is
    //    deleted concurrently.
    if (wavBytes && wavBytes.byteLength > 0) {
      try {
        let canWriteCache = true;
        if (!isSampleBook) {
          const { data: stillExists, error: existsErr } = await caller.admin
            .from('books')
            .select('id')
            .eq('id', bookId)
            .maybeSingle();
          canWriteCache = !existsErr && Boolean(stillExists?.id);
        }

        if (canWriteCache) {
          const { error: uploadErr } = await caller.admin.storage
            .from(AUDIO_BUCKET)
            .upload(cachePath, wavBytes, {
              contentType: 'audio/wav',
              upsert: true,
            });
          if (uploadErr) {
            console.warn(
              '[page-narrate] audio cache write skipped:',
              uploadErr.message,
            );
          } else if (!isSampleBook) {
            // Post-upload existence check: if verification fails, immediately
            // remove the just-uploaded object; if the book is confirmed gone,
            // remove it and durably enqueue cleanup (failing loudly if requeue fails).
            const { data: stillExistsAfter, error: afterErr } = await caller.admin
              .from('books')
              .select('id')
              .eq('id', bookId)
              .maybeSingle();
            if (afterErr) {
              console.error(
                '[page-narrate] post-upload book verification failed; removing uploaded audio:',
                afterErr.message,
              );
              const { error: rmErr } = await caller.admin.storage
                .from(AUDIO_BUCKET)
                .remove([cachePath]);
              if (rmErr) {
                console.error(
                  '[page-narrate] failed to remove unverified audio object:',
                  rmErr.message,
                );
              }
            } else if (!stillExistsAfter?.id) {
              const { error: rmErr } = await caller.admin.storage
                .from(AUDIO_BUCKET)
                .remove([cachePath]);
              if (rmErr) {
                console.warn(
                  '[page-narrate] post-delete audio remove failed; requeueing:',
                  rmErr.message,
                );
              }
              const { error: requeueErr } = await caller.admin
                .from('storage_cleanup_jobs')
                .upsert(
                  {
                    book_id: bookId,
                    bucket: AUDIO_BUCKET,
                    prefix: folder,
                    next_retry_at: new Date().toISOString(),
                    last_error: rmErr ? rmErr.message.slice(0, 500) : null,
                  },
                  { onConflict: 'bucket,prefix' },
                );
              if (requeueErr) {
                console.error(
                  '[page-narrate] failed to enqueue storage cleanup job after book deletion:',
                  requeueErr.message,
                );
                throw new HttpError(
                  500,
                  'Book was deleted during narration and cleanup requeue failed',
                );
              }
            } else {
              const { data: existingFiles } = await caller.admin.storage
                .from(AUDIO_BUCKET)
                .list(folder, { limit: 100 });
              if (existingFiles && existingFiles.length > 0) {
                const cutoffMs = Date.now() - AUDIO_RETENTION_MS;
                const toDelete: string[] = [];
                for (const entry of existingFiles) {
                  const name = entry.name;
                  if (!name || name === fileName) continue;
                  const isOlderPageTake = Boolean(pageId) && name.startsWith(`${pageId}-`);
                  const ts = Date.parse(String(entry.updated_at ?? entry.created_at ?? ''));
                  const isExpired = !Number.isNaN(ts) && ts < cutoffMs;
                  if (isOlderPageTake || isExpired) {
                    toDelete.push(`${folder}/${name}`);
                  }
                }
                if (toDelete.length > 0) {
                  await caller.admin.storage
                    .from(AUDIO_BUCKET)
                    .remove(toDelete)
                    .catch((err) =>
                      console.warn('[page-narrate] stale audio cleanup error:', err)
                    );
                }
              }
            }
          }
        }
      } catch (cacheWriteErr) {
        if (cacheWriteErr instanceof HttpError) throw cacheWriteErr;
        console.warn(
          '[page-narrate] audio cache write error:',
          cacheWriteErr instanceof Error
            ? cacheWriteErr.message
            : String(cacheWriteErr),
        );
      }
    }

    return new Response(
      JSON.stringify({
        audio_base64: base64Wav,
        audio_unavailable: base64Wav === null,
        mime_type: 'audio/wav',
        cached: false,
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  } catch (err) {
    return errorResponse(err);
  }
});
