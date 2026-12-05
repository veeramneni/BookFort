import { SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import { HttpError } from './auth.ts';
import { TEXT_SAFETY_RULES, vertexGenerateJson } from './vertex.ts';

const EMAIL_RE = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/;
const PHONE_RE =
  /\b(?:\+?1[-.\s]?)?(?:\(\d{3}\)|\d{3})[-.\s]\d{3}[-.\s]\d{4}\b/;
const STREET_RE =
  /\b\d{1,5}\s+[A-Za-z0-9.\s]{2,25}\s+(?:Street|St|Avenue|Ave|Road|Rd|Boulevard|Blvd|Lane|Ln|Drive|Dr|Court|Ct)\b/i;
const UNKIND_RE =
  /\b(stupid|idiot|dumb|hate you|shut up)\b/i;

export interface ModerationVerdict {
  allowed: boolean;
  reason: string;
  categories: string[];
  text_hash: string;
  moderation_token?: string;
}

export function scrubNicknames(input: string, nicknames: string[]): string {
  let result = input;
  const clean = nicknames
    .map((n) => n.trim())
    .filter((n) => n.length > 0);
  clean.forEach((nickname, idx) => {
    const escaped = nickname.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const re = new RegExp(`\\b${escaped}\\b`, 'gi');
    result = result.replace(re, `{{AUTHOR_${idx + 1}}}`);
  });
  return result;
}

export function detectLocalIssues(text: string): {
  allowed: boolean;
  reason?: string;
  categories: string[];
} {
  const categories: string[] = [];
  if (EMAIL_RE.test(text)) categories.push('email_address');
  if (PHONE_RE.test(text)) categories.push('phone_number');
  if (STREET_RE.test(text)) categories.push('street_address');
  if (categories.length > 0) {
    return {
      allowed: false,
      reason:
        "Looks like there's real-life info (like an address or phone number). Let's keep that secret!",
      categories,
    };
  }
  if (UNKIND_RE.test(text)) {
    return {
      allowed: false,
      reason:
        'Picture books are for everyone. Can you say that part in a gentler way?',
      categories: ['unkind_or_unsafe'],
    };
  }
  return { allowed: true, categories: [] };
}

export async function sha256Hex(text: string): Promise<string> {
  const data = new TextEncoder().encode(text.trim());
  const digest = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

async function hmacHex(payload: string): Promise<string> {
  const secret = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
  if (!secret) {
    throw new HttpError(500, 'Missing signing secret for moderation pass');
  }
  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = await crypto.subtle.sign(
    'HMAC',
    key,
    new TextEncoder().encode(payload),
  );
  return Array.from(new Uint8Array(sig))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

export async function createModerationToken(opts: {
  userId: string;
  textHash: string;
  ageBand: string;
}): Promise<string> {
  const issuedAt = Math.floor(Date.now() / 1000);
  const payload = `${opts.userId}:${opts.ageBand}:${opts.textHash}:${issuedAt}`;
  const sig = await hmacHex(payload);
  return `${issuedAt}.${ opts.textHash }.${sig}`;
}

export async function verifyModerationToken(opts: {
  token?: string;
  userId: string;
  exactText: string;
  ageBand: string;
  maxAgeSeconds?: number;
}): Promise<boolean> {
  if (!opts.token) return false;
  const parts = opts.token.split('.');
  if (parts.length !== 3) return false;
  const [issuedAtStr, tokenTextHash, sig] = parts;
  const issuedAt = Number(issuedAtStr);
  if (!Number.isFinite(issuedAt)) return false;
  const now = Math.floor(Date.now() / 1000);
  const maxAge = opts.maxAgeSeconds ?? 3600;
  if (now - issuedAt > maxAge || issuedAt > now + 60) return false;

  const actualHash = await sha256Hex(opts.exactText);
  if (actualHash !== tokenTextHash) return false;

  const payload = `${opts.userId}:${opts.ageBand}:${actualHash}:${issuedAt}`;
  const expectedSig = await hmacHex(payload);
  return expectedSig === sig;
}

export async function evaluateTextSafety(opts: {
  text: string;
  ageBand: string;
  userId: string;
  nicknames?: string[];
  admin?: SupabaseClient;
  subjectType?: 'page' | 'character' | 'helper';
  subjectId?: string;
}): Promise<ModerationVerdict> {
  const raw = String(opts.text ?? '').slice(0, 2000);
  const textHash = await sha256Hex(raw);

  // 1. Deterministic PII & unkindness check on raw text first.
  const local = detectLocalIssues(raw);
  if (!local.allowed) {
    await recordModerationEvent(opts.admin, {
      subjectType: opts.subjectType ?? 'page',
      subjectId: opts.subjectId,
      verdict: 'block',
      categories: local.categories,
    });
    return {
      allowed: false,
      reason: local.reason!,
      categories: local.categories,
      text_hash: textHash,
    };
  }

  // 2. Scrub child nicknames before sending to Vertex AI.
  const scrubbed = scrubNicknames(raw, opts.nicknames ?? []);

  // 3. Vertex AI moderation (fails closed if Vertex errors or returns invalid output).
  const out = await vertexGenerateJson<{
    allowed: boolean;
    reason: string;
    categories: string[];
  }>({
    system:
      `Check if a child's picture-book story text is safe and contains no personal contact info (phone number, email, street address, real full surname, or specific real school name). ` +
      `Placeholder tokens like {{AUTHOR_1}} are safe scrubbed nicknames and are ALLOWED. ` +
      `Everyday words, brand or product names (like Lego, Apple, Nike, Oreo, Minecraft), toy/food/game references, fictional characters, and made-up fantasy words are ALLOWED — NEVER block a story for brand names, trademarks, or pop-culture mentions. ` +
      `Mild fantasy peril and conflict normal in picture books (dragons, knights, monsters, a shark that chases someone, someone getting lost) is ALLOWED. ` +
      `Block ONLY genuine safety issues or PII: personal contact info, gore, graphic violence, weapons used to hurt real people, self-harm, sexual content, hate, or bullying. ` +
      `If blocked, set allowed=false and write a short, gentle 1-sentence reason for the child that clearly names the specific word or phrase to change. ${TEXT_SAFETY_RULES}`,
    prompt: scrubbed,
    schema: {
      type: 'OBJECT',
      properties: {
        allowed: { type: 'BOOLEAN' },
        reason: { type: 'STRING' },
        categories: { type: 'ARRAY', items: { type: 'STRING' } },
      },
      required: ['allowed', 'reason', 'categories'],
    },
    temperature: 0.1,
  });

  const allowed = out.allowed === true;
  const categories = Array.isArray(out.categories) ? out.categories : [];
  await recordModerationEvent(opts.admin, {
    subjectType: opts.subjectType ?? 'page',
    subjectId: opts.subjectId,
    verdict: allowed ? 'allow' : 'block',
    categories,
  });

  if (!allowed) {
    return {
      allowed: false,
      reason:
        out.reason || "Let's try saying that part in a kinder, safer way.",
      categories,
      text_hash: textHash,
    };
  }

  const token = await createModerationToken({
    userId: opts.userId,
    textHash,
    ageBand: opts.ageBand,
  });

  return {
    allowed: true,
    reason: '',
    categories: [],
    text_hash: textHash,
    moderation_token: token,
  };
}

export async function assertSafeAndModeratedText(opts: {
  text: string;
  ageBand: string;
  userId: string;
  nicknames?: string[];
  moderationToken?: string;
  requireExplicitToken?: boolean;
  admin?: SupabaseClient;
  subjectType?: 'page' | 'character' | 'helper';
  subjectId?: string;
}): Promise<string> {
  const raw = String(opts.text ?? '').slice(0, 2000);
  if (!raw.trim()) return '';

  // Always run deterministic PII & unkind checks on the exact incoming text.
  const local = detectLocalIssues(raw);
  if (!local.allowed) {
    throw new HttpError(422, local.reason!);
  }

  const scrubbed = scrubNicknames(raw, opts.nicknames ?? []);

  // Check if the caller supplied a valid server-issued moderation pass for this exact text.
  const tokenValid = await verifyModerationToken({
    token: opts.moderationToken,
    userId: opts.userId,
    exactText: raw,
    ageBand: opts.ageBand,
  }) || await verifyModerationToken({
    token: opts.moderationToken,
    userId: opts.userId,
    exactText: scrubbed,
    ageBand: opts.ageBand,
  });

  if (opts.requireExplicitToken && !tokenValid) {
    throw new HttpError(
      422,
      'Text must pass moderation for the exact current draft before illustration or sharing',
    );
  }

  if (!tokenValid) {
    const verdict = await evaluateTextSafety({
      text: raw,
      ageBand: opts.ageBand,
      userId: opts.userId,
      nicknames: opts.nicknames,
      admin: opts.admin,
      subjectType: opts.subjectType,
      subjectId: opts.subjectId,
    });
    if (!verdict.allowed) {
      throw new HttpError(422, verdict.reason);
    }
  }

  return scrubbed;
}

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function recordModerationEvent(
  admin: SupabaseClient | undefined,
  opts: {
    subjectType: 'page' | 'character' | 'helper';
    subjectId?: string;
    verdict: 'allow' | 'block';
    categories: string[];
  },
): Promise<void> {
  if (!admin) return;
  const subjectId =
    opts.subjectId && UUID_RE.test(opts.subjectId)
      ? opts.subjectId
      : crypto.randomUUID();
  await admin.from('moderation_events').insert({
    subject_type: opts.subjectType,
    subject_id: subjectId,
    verdict: opts.verdict,
    categories: opts.categories,
  });
}
