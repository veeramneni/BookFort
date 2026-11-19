import {
  errorResponse,
  HttpError,
  requireAuthorizedCaller,
  sanitizeId,
} from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  assertSafeAndModeratedText,
  sha256Hex,
} from '../_shared/moderation.ts';
import { vertexGenerateSpeech } from '../_shared/vertex.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const body = await req.json();
    const bookId = sanitizeId(body.book_id, 'book_id');
    const pageId = body.page_id
      ? sanitizeId(body.page_id, 'page_id')
      : undefined;
    const ageBand = String(body.age_band ?? '8-10');
    const rawText = String(body.text ?? '').slice(0, 1500);
    const moderationToken = body.moderation_token
      ? String(body.moderation_token)
      : undefined;
    const expectedTextHash = body.text_hash
      ? String(body.text_hash)
      : undefined;

    if (!rawText.trim()) {
      throw new HttpError(400, 'Empty text');
    }

    // 1. Authenticate caller, verify parental consent, and check book membership.
    const caller = await requireAuthorizedCaller(req, {
      bookId,
      requireBookAccess: true,
    });

    // 2. Verify privacy (PII + nickname scrubbing) and explicit moderation pass for narrated text.
    if (expectedTextHash) {
      const actualHash = await sha256Hex(rawText);
      if (actualHash !== expectedTextHash) {
        throw new HttpError(
          422,
          'Page text changed after moderation; please re-check before narration',
        );
      }
    }

    const safeText = await assertSafeAndModeratedText({
      text: rawText,
      ageBand,
      userId: caller.userId,
      nicknames: caller.nicknames,
      moderationToken,
      requireExplicitToken: true,
      admin: caller.admin,
      subjectType: 'page',
      subjectId: pageId,
    });

    const { base64Wav } = await vertexGenerateSpeech({
      text: safeText,
      voiceName: 'Puck',
    });

    return new Response(
      JSON.stringify({
        audio_base64: base64Wav,
        mime_type: 'audio/wav',
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  } catch (err) {
    return errorResponse(err);
  }
});
