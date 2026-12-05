import {
  enforceRateLimit,
  errorResponse,
  requireAuthorizedCaller,
  sanitizeId,
} from '../_shared/auth.ts';
import { corsHeaders } from '../_shared/cors.ts';
import {
  assertSafeAndModeratedText,
  scrubNicknames,
} from '../_shared/moderation.ts';
import { TEXT_SAFETY_RULES, vertexGenerateJson } from '../_shared/vertex.ts';

interface TextFix {
  original: string;
  replacement: string;
  reason: string;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const body = await req.json();
    const mode = body.mode === 'polish' ? 'polish' : 'coach';
    const bookId = body.book_id
      ? sanitizeId(body.book_id, 'book_id')
      : undefined;
    const ageBand = String(body.age_band ?? '8-10');
    const rawStoryIdea = String(body.story_idea ?? '').slice(0, 400);
    const rawPageText = String(body.page_text ?? '').slice(0, 1500);
    const rawPrevText = String(body.previous_text ?? '').slice(0, 600);
    const rawCharNames = Array.isArray(body.character_names)
      ? body.character_names.map((n: unknown) => String(n).slice(0, 40)).slice(0, 8)
      : [];
    const moderationToken = body.moderation_token
      ? String(body.moderation_token)
      : undefined;

    // 1. Authenticate caller, verify parental consent, and verify book access when book_id is supplied.
    const caller = await requireAuthorizedCaller(req, {
      bookId,
      requireBookAccess: Boolean(bookId),
    });

    await enforceRateLimit(caller.admin, caller.userId, 'story-helper');

    // 2. Opt-in spelling & grammar polish mode: never rewrites the story or adds new plot.
    if (mode === 'polish') {
      if (!rawPageText.trim()) {
        return new Response(JSON.stringify({ fixes: [] }), {
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        });
      }

      const safePageText = await assertSafeAndModeratedText({
        text: rawPageText,
        ageBand,
        userId: caller.userId,
        nicknames: caller.nicknames,
        moderationToken,
        admin: caller.admin,
        subjectType: 'helper',
      });

      const charList = rawCharNames
        .map((n) => scrubNicknames(n, caller.nicknames))
        .filter((n) => n.trim().length > 0)
        .join(', ');

      const out = await vertexGenerateJson<{ fixes: TextFix[] }>({
        system:
          'You are Hoot, a gentle spelling & grammar editor helping a young author (around ages 6-10) polish their OWN picture-book page using friendly, concise language. ' +
          'STRICT RULES: ' +
          '(1) NEVER add new plot, new ideas, or extra sentences, and NEVER rewrite the child\'s creative voice. ' +
          '(2) Suggest up to 5 small, exact span fixes ONLY for spelling, capitalization, punctuation, or clear grammar errors (like "runned" -> "ran" or "i went" -> "I went"). ' +
          '(3) Keep character names and playful made-up fantasy words unchanged. ' +
          '(4) Each "original" MUST be an exact, verbatim short substring (1 to 10 words) copied from the child\'s text. ' +
          '(5) Each "reason" must be a warm, kid-friendly tip in 2 to 6 words (e.g. "Past tense", "Capital letter", "Spelling fix", "Add a period"). ' +
          '(6) If the text already reads well, return an empty fixes list []. ' +
          `Placeholder tokens like {{AUTHOR_1}} must be kept untouched. ${TEXT_SAFETY_RULES}`,
        prompt:
          (charList ? `Character names (keep exact spelling): ${charList}\n\n` : '') +
          `Child's page text:\n${safePageText}`,
        schema: {
          type: 'OBJECT',
          properties: {
            fixes: {
              type: 'ARRAY',
              items: {
                type: 'OBJECT',
                properties: {
                  original: { type: 'STRING' },
                  replacement: { type: 'STRING' },
                  reason: { type: 'STRING' },
                },
                required: ['original', 'replacement', 'reason'],
              },
            },
          },
          required: ['fixes'],
        },
        temperature: 0.2,
      });

      // Server-side validation: every fix must match verbatim in safePageText,
      // actually change something, and remain concise (never an AI paragraph).
      const seen = new Set<string>();
      const fixes = (out.fixes ?? [])
        .map((f) => ({
          original: String(f.original ?? '').trim(),
          replacement: String(f.replacement ?? '').trim(),
          reason: String(f.reason ?? 'Helpful polish').trim().slice(0, 60),
        }))
        .filter((f) => {
          if (!f.original || !f.replacement || f.original === f.replacement) {
            return false;
          }
          if (!safePageText.includes(f.original)) return false;
          const origWords = f.original.split(/\s+/).length;
          const replWords = f.replacement.split(/\s+/).length;
          // Reject large rewrites or additions that look like AI ghost-writing.
          if (origWords > 12 || replWords > origWords + 3) return false;
          if (seen.has(f.original)) return false;
          seen.add(f.original);
          return true;
        })
        .slice(0, 5);

      return new Response(JSON.stringify({ fixes }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      });
    }

    // 3. Default Socratic coaching mode: ask questions & offer word ideas only.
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
        'You are Hoot, a friendly writing coach for a young author (around ages 6-10) writing their OWN picture book. Use warm, clear, concise language. ' +
        'STRICT RULES: Never write story sentences or continue the story. ' +
        'Only (1) ask up to 3 short open questions (maximum 12 words each, ending with ?) ' +
        `and (2) offer up to 5 word ideas (max 3 words each). ${TEXT_SAFETY_RULES}`,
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
