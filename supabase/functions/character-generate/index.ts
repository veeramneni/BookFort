import {
  checkUsageQuota,
  consumeUsageQuota,
  enforceRateLimit,
  errorResponse,
  HttpError,
  refundUsageQuota,
  requireAuthorizedCaller,
  sanitizeId,
} from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  assertSafeAndModeratedText,
  scrubNicknames,
  sha256Hex,
} from '../_shared/moderation.ts';
import {
  ART_STYLES,
  SAFETY_RULES,
  vertexGenerateImage,
  vertexGenerateJson,
} from '../_shared/vertex.ts';

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const body = await req.json();
    const bookId = sanitizeId(body.book_id, 'book_id');
    const characterId = body.character_id
      ? sanitizeId(body.character_id, 'character_id')
      : undefined;
    const styleId = String(body.art_style ?? 'watercolor');
    const ageBand = String(body.age_band ?? '8-10');
    const rawName = String(body.name ?? 'Hero').slice(0, 40);
    const rawSpecies = String(body.species ?? 'Character').slice(0, 40);
    const rawKidDesc = String(body.kid_description ?? '').slice(0, 400);
    const rawExtra = Array.isArray(body.extra_details)
      ? body.extra_details.map((d: unknown) => String(d)).join('. ').slice(0, 400)
      : '';
    const moderationToken = body.moderation_token
      ? String(body.moderation_token)
      : undefined;
    const expectedTextHash = body.text_hash
      ? String(body.text_hash)
      : undefined;
    const styleText = ART_STYLES[styleId] ?? ART_STYLES.watercolor;

    // 1. Authenticate caller, check parental consent, and verify book membership
    // without spending quota yet (quota is consumed only after validation,
    // generation, and upload succeed).
    const caller = await requireAuthorizedCaller(req, {
      bookId,
      requireBookAccess: true,
    });

    await enforceRateLimit(caller.admin, caller.userId, 'character-generate');

    // 2. Enforce privacy (PII + nickname scrubbing) and explicit moderation on character fields.
    const combinedRaw = [rawName, rawSpecies, rawKidDesc, rawExtra]
      .filter((s) => s.trim().length > 0)
      .join('. ');

    if (expectedTextHash) {
      const actualHash = await sha256Hex(combinedRaw);
      if (actualHash !== expectedTextHash) {
        throw new HttpError(
          422,
          'Character description changed after moderation; please re-check before generating',
        );
      }
    }

    await assertSafeAndModeratedText({
      text: combinedRaw,
      ageBand,
      userId: caller.userId,
      nicknames: caller.nicknames,
      moderationToken,
      requireExplicitToken: true,
      admin: caller.admin,
      subjectType: 'character',
      subjectId: characterId,
    });

    const name = scrubNicknames(rawName, caller.nicknames);
    const species = scrubNicknames(rawSpecies, caller.nicknames);
    const kidDesc = scrubNicknames(rawKidDesc, caller.nicknames);
    const extra = scrubNicknames(rawExtra, caller.nicknames);

    // 3. Pre-flight quota check (read-only) so exhausted accounts fail fast
    // before invoking Vertex AI without charging failed generations.
    await checkUsageQuota(caller.admin, caller.userId, 1);

    const spec = await vertexGenerateJson<{
      visual_description: string;
      palette: string[];
    }>({
      system:
        "Turn a child's character description into a precise visual specification (max 60 words) for an illustrator. " +
        SAFETY_RULES,
      prompt: `Name: ${name}\nSpecies: ${species}\nDescription: ${kidDesc} ${extra}`,
      schema: {
        type: 'OBJECT',
        properties: {
          visual_description: { type: 'STRING' },
          palette: { type: 'ARRAY', items: { type: 'STRING' } },
        },
        required: ['visual_description', 'palette'],
      },
      temperature: 0.4,
    });

    const imagePrompt =
      "Character reference sheet for a children's picture book. Single character, full body, front-facing, centered, plain off-white background, no text. " +
      `Style: ${styleText}. Character: ${name} (${species}). ${spec.visual_description}. ` +
      `Palette: ${spec.palette.join(', ')}. ${SAFETY_RULES}`;

    const img = await vertexGenerateImage({ prompt: imagePrompt });

    const fileId = characterId ?? crypto.randomUUID();
    const ext = img.mimeType === 'image/jpeg'
      ? 'jpg'
      : img.mimeType === 'image/webp'
      ? 'webp'
      : 'png';
    const path = `books/${bookId}/characters/${fileId}-${Date.now()}.${ext}`;
    const { error: uploadErr } = await caller.admin.storage
      .from('book-images')
      .upload(path, img.bytes, {
        contentType: img.mimeType,
        upsert: true,
      });
    if (uploadErr) {
      throw new HttpError(
        500,
        `Failed to upload character sheet: ${uploadErr.message}`,
      );
    }

    const { data: signed, error: signErr } = await caller.admin.storage
      .from('book-images')
      .createSignedUrl(path, 60 * 60 * 24 * 7);
    if (signErr || !signed?.signedUrl) {
      await caller.admin.storage.from('book-images').remove([path]).catch(() => {});
      throw new HttpError(
        500,
        `Failed to create signed URL for character sheet: ${signErr?.message ?? 'missing signed URL'}`,
      );
    }

    // 4. Consume quota atomically now that validation, generation, and upload succeeded.
    try {
      await consumeUsageQuota(caller.admin, caller.userId, 1);
    } catch (quotaErr) {
      await caller.admin.storage.from('book-images').remove([path]).catch(() => {});
      throw quotaErr;
    }

    if (characterId && UUID_RE.test(bookId) && UUID_RE.test(characterId)) {
      const { data: updatedChars, error: charUpdateErr } = await caller.admin
        .from('characters')
        .update({
          locked_description: spec,
          reference_image_path: path,
          status: 'succeeded',
        })
        .eq('id', characterId)
        .eq('book_id', bookId)
        .select('id');
      if (charUpdateErr || !updatedChars || updatedChars.length === 0) {
        await caller.admin.storage.from('book-images').remove([path]).catch(() => {});
        await refundUsageQuota(caller.admin, caller.userId, 1);
        throw new HttpError(
          500,
          charUpdateErr
            ? `Failed to persist character sheet: ${charUpdateErr.message}`
            : 'Character could not be found to save reference sheet',
        );
      }
    }

    return new Response(
      JSON.stringify({
        visual_description: spec.visual_description,
        palette: spec.palette,
        image_path: path,
        image_url: signed.signedUrl,
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  } catch (err) {
    return errorResponse(err);
  }
});
