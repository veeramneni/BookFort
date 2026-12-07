import {
  assertBookScopedStoragePath,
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

interface CharacterInput {
  id: string;
  name: string;
  species: string;
  visual_description: string;
  image_path?: string;
}

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const body = await req.json();
    const bookId = sanitizeId(body.book_id, 'book_id');

    // Support fetching fresh signed URLs for persisted object paths after checking book access.
    if (body.action === 'sign_url' || body.action === 'sign_urls') {
      const caller = await requireAuthorizedCaller(req, {
        bookId,
        requireBookAccess: true,
      });
      const singlePath = body.image_path ? String(body.image_path) : undefined;
      const rawPaths: string[] = Array.isArray(body.image_paths)
        ? body.image_paths.map((p: unknown) => String(p))
        : singlePath
          ? [singlePath]
          : [];
      if (rawPaths.length === 0 || rawPaths.length > 40) {
        throw new HttpError(400, 'Provide between 1 and 40 image paths to sign');
      }

      const urls: Record<string, string> = {};
      for (const rawPath of rawPaths) {
        const safePath = assertBookScopedStoragePath(bookId, rawPath);
        const { data: signed, error: signErr } = await caller.admin.storage
          .from('book-images')
          .createSignedUrl(safePath, 60 * 60 * 24 * 7);
        if (!signErr && signed?.signedUrl) {
          urls[safePath] = signed.signedUrl;
        }
      }
      return new Response(
        JSON.stringify({
          image_path: singlePath ? assertBookScopedStoragePath(bookId, singlePath) : undefined,
          image_url: singlePath ? (urls[singlePath] ?? '') : undefined,
          urls,
        }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
      );
    }

    const pageId = sanitizeId(body.page_id, 'page_id');
    const styleId = String(body.art_style ?? 'watercolor');
    const ageBand = String(body.age_band ?? '8-10');
    const rawPageText = String(body.page_text ?? '').slice(0, 1500);
    const rawPrevText = String(body.previous_text ?? '').slice(0, 800);
    const rawArtNote = String(body.art_note ?? '').slice(0, 300);
    const rawRefPagePath = body.reference_page_image_path
      ? String(body.reference_page_image_path).trim()
      : undefined;
    const moderationToken = body.moderation_token
      ? String(body.moderation_token)
      : undefined;
    const expectedTextHash = body.text_hash
      ? String(body.text_hash)
      : undefined;
    const characters = (body.characters ?? []) as CharacterInput[];
    const styleText = ART_STYLES[styleId] ?? ART_STYLES.watercolor;

    if (!rawPageText.trim()) {
      throw new HttpError(400, 'Page text cannot be empty');
    }

    // 1. Authenticate caller, verify parental consent, and check book membership
    // without spending quota yet (quota is consumed only after validation,
    // generation, and upload succeed).
    const caller = await requireAuthorizedCaller(req, {
      bookId,
      requireBookAccess: true,
    });

    await enforceRateLimit(caller.admin, caller.userId, 'page-illustrate');

    // 2. Verify that the exact draft sent to illustration matches the moderated text hash & token.
    if (expectedTextHash) {
      const actualHash = await sha256Hex(rawPageText);
      if (actualHash !== expectedTextHash) {
        throw new HttpError(
          422,
          'Page text changed after moderation; please re-check before illustrating',
        );
      }
    }

    if (UUID_RE.test(bookId) && UUID_RE.test(pageId)) {
      const { data: dbPage } = await caller.admin
        .from('pages')
        .select('text, moderation_status')
        .eq('id', pageId)
        .eq('book_id', bookId)
        .maybeSingle();
      if (dbPage) {
        if (dbPage.moderation_status !== 'clean') {
          throw new HttpError(
            422,
            'Page must pass moderation before illustration',
          );
        }
        const scrubbedDbText = scrubNicknames(String(dbPage.text ?? ''), caller.nicknames);
        if (dbPage.text !== rawPageText && scrubbedDbText !== rawPageText) {
          throw new HttpError(
            422,
            'Page draft does not match the moderated record',
          );
        }
      }
    }

    const pageText = await assertSafeAndModeratedText({
      text: rawPageText,
      ageBand,
      userId: caller.userId,
      nicknames: caller.nicknames,
      moderationToken,
      requireExplicitToken: true,
      admin: caller.admin,
      subjectType: 'page',
      subjectId: pageId,
    });

    const prevText = rawPrevText.trim()
      ? await assertSafeAndModeratedText({
          text: rawPrevText,
          ageBand,
          userId: caller.userId,
          nicknames: caller.nicknames,
          admin: caller.admin,
          subjectType: 'page',
        })
      : '';

    const artNote = rawArtNote.trim()
      ? await assertSafeAndModeratedText({
          text: rawArtNote,
          ageBand,
          userId: caller.userId,
          nicknames: caller.nicknames,
          admin: caller.admin,
          subjectType: 'page',
        })
      : '';

    // 3. Load book-owned characters from DB if persisted, and enforce strict book-scoped storage paths.
    const dbCharMap = new Map<string, string>();
    if (UUID_RE.test(bookId)) {
      const { data: dbChars } = await caller.admin
        .from('characters')
        .select('id, reference_image_path')
        .eq('book_id', bookId);
      for (const row of dbChars ?? []) {
        if (row.id && row.reference_image_path) {
          dbCharMap.set(String(row.id), String(row.reference_image_path));
        }
      }
    }

    const refs: Array<{ mimeType: string; data: string }> = [];
    const charDescriptions: string[] = [];
    const safeCharLines: string[] = [];

    for (const c of characters.slice(0, 6)) {
      const safeName = scrubNicknames(String(c.name ?? '').slice(0, 40), caller.nicknames);
      const safeSpecies = scrubNicknames(String(c.species ?? '').slice(0, 40), caller.nicknames);
      const safeDesc = await assertSafeAndModeratedText({
        text: `${safeName} (${safeSpecies}): ${String(c.visual_description ?? '').slice(0, 400)}`,
        ageBand,
        userId: caller.userId,
        nicknames: caller.nicknames,
        admin: caller.admin,
        subjectType: 'character',
      });
      safeCharLines.push(`- ${sanitizeId(c.id, 'character.id')}: ${safeName} (${safeSpecies})`);
      charDescriptions.push(safeDesc);

      // Prefer the server-stored reference path for this book's character; otherwise strictly enforce
      // that any supplied path is scoped under `books/<bookId>/characters/<file>`.
      const candidatePath = dbCharMap.get(c.id) ?? c.image_path;
      if (candidatePath) {
        const verifiedPath = assertBookScopedStoragePath(
          bookId,
          candidatePath,
          'characters',
        );
        if (dbCharMap.size > 0 && !Array.from(dbCharMap.values()).includes(verifiedPath)) {
          throw new HttpError(
            403,
            'Character reference image does not belong to this book',
          );
        }
        const { data: blob } = await caller.admin.storage
          .from('book-images')
          .download(verifiedPath);
        if (blob) {
          const bytes = new Uint8Array(await blob.arrayBuffer());
          let bin = '';
          for (const b of bytes) bin += String.fromCharCode(b);
          const fallbackMime = verifiedPath.endsWith('.jpg') || verifiedPath.endsWith('.jpeg')
            ? 'image/jpeg'
            : verifiedPath.endsWith('.webp')
            ? 'image/webp'
            : 'image/png';
          refs.push({ mimeType: blob.type || fallbackMime, data: btoa(bin) });
        }
      }
    }

    // Optionally attach a book-scoped earlier page illustration so recurring
    // side animals/props (e.g. a turtle from Page 2) stay visually consistent.
    let hasRefPageImage = false;
    if (rawRefPagePath) {
      const verifiedPagePath = assertBookScopedStoragePath(
        bookId,
        rawRefPagePath,
        'pages',
      );
      const { data: blob } = await caller.admin.storage
        .from('book-images')
        .download(verifiedPagePath);
      if (blob) {
        const bytes = new Uint8Array(await blob.arrayBuffer());
        let bin = '';
        for (const b of bytes) bin += String.fromCharCode(b);
        const fallbackMime = verifiedPagePath.endsWith('.jpg') || verifiedPagePath.endsWith('.jpeg')
          ? 'image/jpeg'
          : verifiedPagePath.endsWith('.webp')
          ? 'image/webp'
          : 'image/png';
        refs.push({ mimeType: blob.type || fallbackMime, data: btoa(bin) });
        hasRefPageImage = true;
      }
    }

    // 4. Pre-flight quota check (read-only) so exhausted accounts fail fast
    // before invoking Vertex AI without charging failed generations.
    await checkUsageQuota(caller.admin, caller.userId, 1);

    const charList = safeCharLines.join('\n');

    const scene = await vertexGenerateJson<{
      scene: string;
      characters_present: string[];
      composition: string;
    }>({
      system:
        "You are an art director for a children's picture book written by kids. Turn the child's page text and optional picture direction into a short illustration brief (max 60 words). Follow the child's picture direction closely while never changing the story. " +
        SAFETY_RULES,
      prompt:
        `Characters:\n${charList}\n\nPrevious page: ${prevText}\n\nChild's page text: ${pageText}` +
        (artNote ? `\n\nChild's picture direction: ${artNote}` : ''),
      schema: {
        type: 'OBJECT',
        properties: {
          scene: { type: 'STRING' },
          characters_present: { type: 'ARRAY', items: { type: 'STRING' } },
          composition: { type: 'STRING' },
        },
        required: ['scene', 'characters_present', 'composition'],
      },
      temperature: 0.4,
    });

    const imagePrompt =
      `Illustrate one square page of a children's picture book. Style: ${styleText}.\n` +
      (charDescriptions.length
        ? `Keep each character identical to their reference sheet:\n${charDescriptions.join('\n')}\n`
        : '') +
      (hasRefPageImage
        ? `The last attached reference image is an earlier page from this same book: keep any recurring side animals, creatures, or props mentioned in the scene/direction looking visually consistent with that earlier page, while creating a fresh composition for this new scene.\n`
        : '') +
      (artNote ? `Child's art direction (follow this!): ${artNote}\n` : '') +
      `Scene: ${scene.scene}\nComposition: ${scene.composition}\n` +
      `Full-bleed square illustration, no text, no letters, no speech bubbles. ${SAFETY_RULES}`;

    const img = await vertexGenerateImage({
      prompt: imagePrompt,
      references: refs,
    });

    const ext = img.mimeType === 'image/jpeg'
      ? 'jpg'
      : img.mimeType === 'image/webp'
      ? 'webp'
      : 'png';
    const path = `books/${bookId}/pages/${pageId}-${Date.now()}.${ext}`;
    const { error: uploadErr } = await caller.admin.storage
      .from('book-images')
      .upload(path, img.bytes, {
        contentType: img.mimeType,
        upsert: true,
      });
    if (uploadErr) {
      throw new HttpError(
        500,
        `Failed to upload page illustration: ${uploadErr.message}`,
      );
    }

    const { data: signed, error: signErr } = await caller.admin.storage
      .from('book-images')
      .createSignedUrl(path, 60 * 60 * 24 * 7);
    if (signErr || !signed?.signedUrl) {
      await caller.admin.storage.from('book-images').remove([path]).catch(() => {});
      throw new HttpError(
        500,
        `Failed to create signed URL for page illustration: ${signErr?.message ?? 'missing signed URL'}`,
      );
    }

    // 5. Consume quota atomically now that validation, generation, and upload succeeded.
    try {
      await consumeUsageQuota(caller.admin, caller.userId, 1);
    } catch (quotaErr) {
      await caller.admin.storage.from('book-images').remove([path]).catch(() => {});
      throw quotaErr;
    }

    if (UUID_RE.test(bookId) && UUID_RE.test(pageId)) {
      const { data: updatedPages, error: pageUpdateErr } = await caller.admin
        .from('pages')
        .update({
          image_path: path,
          scene_prompt: scene,
          image_status: 'succeeded',
          updated_at: new Date().toISOString(),
        })
        .eq('id', pageId)
        .eq('book_id', bookId)
        .select('id');
      if (pageUpdateErr || !updatedPages || updatedPages.length === 0) {
        await caller.admin.storage.from('book-images').remove([path]).catch(() => {});
        await refundUsageQuota(caller.admin, caller.userId, 1);
        throw new HttpError(
          500,
          pageUpdateErr
            ? `Failed to persist page illustration: ${pageUpdateErr.message}`
            : 'Page could not be found to save illustration',
        );
      }
    }

    return new Response(
      JSON.stringify({
        scene: scene.scene,
        characters_present: scene.characters_present,
        image_path: path,
        image_url: signed.signedUrl,
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  } catch (err) {
    return errorResponse(err);
  }
});
