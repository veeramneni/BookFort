import {
  errorResponse,
  requireAuthorizedCaller,
  sanitizeId,
} from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  assertSafeAndModeratedText,
  scrubNicknames,
} from '../_shared/moderation.ts';
import { SAFETY_RULES, vertexGenerateJson } from '../_shared/vertex.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const body = await req.json();
    const bookId = body.book_id
      ? sanitizeId(body.book_id, 'book_id')
      : undefined;
    const ageBand = String(body.age_band ?? '8-10');
    const rawStoryIdea = String(body.story_idea ?? '').slice(0, 400);
    const rawPageText = String(body.page_text ?? '').slice(0, 1200);
    const rawPrevText = String(body.previous_text ?? '').slice(0, 600);
    const moderationToken = body.moderation_token
      ? String(body.moderation_token)
      : undefined;

    // 1. Authenticate caller, verify parental consent, and verify book access when book_id is supplied.
    const caller = await requireAuthorizedCaller(req, {
      bookId,
      requireBookAccess: Boolean(bookId),
    });

    // 2. Enforce privacy (PII detection + nickname scrubbing) and safety moderation on coaching inputs.
    const combined = [rawStoryIdea, rawPrevText, rawPageText]
      .filter((s) => s.trim().length > 0)
      .join('\n');
    if (combined.trim()) {
      await assertSafeAndModeratedText({
        text: combined,
        ageBand,
        userId: caller.userId,
        nicknames: caller.nicknames,
        moderationToken,
        admin: caller.admin,
        subjectType: 'helper',
      });
    }

    const storyIdea = scrubNicknames(rawStoryIdea, caller.nicknames);
    const pageText = scrubNicknames(rawPageText, caller.nicknames);
    const prevText = scrubNicknames(rawPrevText, caller.nicknames);

    const out = await vertexGenerateJson<{
      questions: string[];
      word_ideas: string[];
    }>({
      system:
        `You are Hoot, a friendly writing coach for a child aged ${ageBand} writing their OWN picture book. ` +
        'STRICT RULES: Never write story sentences or continue the story. ' +
        'Only (1) ask up to 3 short open questions (maximum 12 words each, ending with ?) ' +
        `and (2) offer up to 5 word ideas (max 3 words each). ${SAFETY_RULES}`,
      prompt: `Story idea: ${storyIdea}\nPrevious page: ${prevText}\nCurrent page (written by child): ${pageText}`,
      schema: {
        type: 'OBJECT',
        properties: {
          questions: { type: 'ARRAY', items: { type: 'STRING' } },
          word_ideas: { type: 'ARRAY', items: { type: 'STRING' } },
        },
        required: ['questions', 'word_ideas'],
      },
      temperature: 0.7,
    });

    const questions = (out.questions ?? [])
      .filter(
        (q) => q.trim().endsWith('?') && q.trim().split(/\s+/).length <= 15,
      )
      .slice(0, 3);
    const wordIdeas = (out.word_ideas ?? [])
      .filter((w) => w.trim().split(/\s+/).length <= 3)
      .slice(0, 5);

    return new Response(
      JSON.stringify({
        questions: questions.length
          ? questions
          : ['What happens right after this moment?'],
        word_ideas: wordIdeas,
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' } },
    );
  } catch (err) {
    return errorResponse(err);
  }
});
