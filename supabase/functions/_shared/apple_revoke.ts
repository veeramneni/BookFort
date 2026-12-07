import { HttpError } from './auth.ts';

const DEFAULT_APPLE_CLIENT_ID = 'app.bookfort';
const APPLE_ISSUER = 'https://appleid.apple.com';
const APPLE_JWKS_URL = 'https://appleid.apple.com/auth/keys';

export class AppleRevokeError extends HttpError {
  constructor(
    status: number,
    message: string,
    public readonly code: string,
  ) {
    super(status, message);
    this.name = 'AppleRevokeError';
  }
}

function base64UrlEncode(bytes: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function base64UrlDecode(input: string): Uint8Array {
  const padded =
    input.replace(/-/g, '+').replace(/_/g, '/') +
    '==='.slice((input.length + 3) % 4);
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function pemToDer(pem: string): ArrayBuffer {
  const normalized = pem.replace(/\\n/g, '\n');
  const body = normalized
    .replace(/-----BEGIN [A-Z ]+-----/g, '')
    .replace(/-----END [A-Z ]+-----/g, '')
    .replace(/\s+/g, '');
  const binary = atob(body);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

/**
 * Generates an ES256 client_secret JWT for Apple's Sign in with Apple REST API.
 */
async function buildAppleClientSecret(params: {
  clientId: string;
  teamId: string;
  keyId: string;
  privateKeyPem: string;
}): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(
    new TextEncoder().encode(
      JSON.stringify({ alg: 'ES256', kid: params.keyId }),
    ),
  );
  const payload = base64UrlEncode(
    new TextEncoder().encode(
      JSON.stringify({
        iss: params.teamId,
        iat: now,
        exp: now + 300,
        aud: APPLE_ISSUER,
        sub: params.clientId,
      }),
    ),
  );
  const signingInput = `${header}.${payload}`;

  const cryptoKey = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(params.privateKeyPem),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  );

  const signature = await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' },
    cryptoKey,
    new TextEncoder().encode(signingInput),
  );

  return `${signingInput}.${base64UrlEncode(new Uint8Array(signature))}`;
}

interface AppleJwk extends JsonWebKey {
  kid?: string;
  alg?: string;
}

/**
 * Cryptographically verifies an Apple `id_token` JWT against Apple's published
 * JWKS (`https://appleid.apple.com/auth/keys`), and validates `iss`, `aud`,
 * `exp`, and `sub` before any revocation call is made.
 */
async function verifyAppleIdToken(
  idToken: string,
  expectedClientId: string,
): Promise<{ sub: string }> {
  const parts = idToken.split('.');
  if (parts.length !== 3) {
    throw new AppleRevokeError(
      502,
      'Apple returned a malformed identity token.',
      'apple_token_invalid',
    );
  }
  const [headerB64, payloadB64, sigB64] = parts;

  let header: { kid?: string; alg?: string };
  let payload: { iss?: string; aud?: string | string[]; exp?: number; sub?: string };
  try {
    header = JSON.parse(new TextDecoder().decode(base64UrlDecode(headerB64)));
    payload = JSON.parse(new TextDecoder().decode(base64UrlDecode(payloadB64)));
  } catch {
    throw new AppleRevokeError(
      502,
      'Could not decode Apple identity token.',
      'apple_token_invalid',
    );
  }

  if (header.alg !== 'RS256' || !header.kid) {
    throw new AppleRevokeError(
      502,
      'Unsupported Apple identity token signing algorithm.',
      'apple_token_invalid',
    );
  }

  const jwksResp = await fetch(APPLE_JWKS_URL);
  if (!jwksResp.ok) {
    throw new AppleRevokeError(
      502,
      'Could not fetch Apple public signing keys.',
      'apple_jwks_unavailable',
    );
  }
  const jwks = (await jwksResp.json()) as { keys?: AppleJwk[] };
  const matchingKey = (jwks.keys ?? []).find((k) => k.kid === header.kid);
  if (!matchingKey) {
    throw new AppleRevokeError(
      502,
      'Apple identity token signing key not found.',
      'apple_token_invalid',
    );
  }

  const publicKey = await crypto.subtle.importKey(
    'jwk',
    matchingKey,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['verify'],
  );

  const verified = await crypto.subtle.verify(
    'RSASSA-PKCS1-v1_5',
    publicKey,
    base64UrlDecode(sigB64),
    new TextEncoder().encode(`${headerB64}.${payloadB64}`),
  );
  if (!verified) {
    throw new AppleRevokeError(
      403,
      'Apple identity token signature verification failed.',
      'apple_token_invalid',
    );
  }

  const now = Math.floor(Date.now() / 1000);
  if (payload.iss !== APPLE_ISSUER) {
    throw new AppleRevokeError(
      403,
      'Apple identity token issuer mismatch.',
      'apple_token_invalid',
    );
  }
  const audMatches = Array.isArray(payload.aud)
    ? payload.aud.includes(expectedClientId)
    : payload.aud === expectedClientId;
  if (!audMatches) {
    throw new AppleRevokeError(
      403,
      'Apple identity token audience does not match app.bookfort.',
      'apple_token_invalid',
    );
  }
  if (typeof payload.exp !== 'number' || payload.exp < now - 60) {
    throw new AppleRevokeError(
      401,
      'Apple identity token has expired. Please try again.',
      'apple_token_expired',
    );
  }
  if (typeof payload.sub !== 'string' || !payload.sub.trim()) {
    throw new AppleRevokeError(
      502,
      'Apple identity token is missing a subject identifier.',
      'apple_token_invalid',
    );
  }

  return { sub: payload.sub.trim() };
}

export interface AppleRevokeParams {
  authorizationCode: string | null | undefined;
  expectedAppleSub: string | null | undefined;
  allowManualFallback: boolean;
}

export interface AppleRevokeResult {
  revoked: boolean;
  manualRevokeRequired: boolean;
}

/**
 * Handles Sign in with Apple revocation per Apple Technical Note TN3194:
 * - Uses `APPLE_CLIENT_ID` (defaulting to `app.bookfort`) alongside
 *   `APPLE_TEAM_ID`, `APPLE_KEY_ID`, and `APPLE_PRIVATE_KEY`.
 * - Never silently skips revocation when server secrets are missing.
 * - Verifies that the exchanged Apple `id_token`'s `sub` cryptographically
 *   matches the Apple identity linked to the signed-in BookFort account BEFORE
 *   calling `https://appleid.apple.com/auth/revoke`.
 * - Supports Apple's TN3194 manual fallback (`allowManualFallback: true`) when
 *   a usable Apple credential is unavailable so users are never permanently
 *   blocked from deleting their account.
 */
export async function revokeAppleAuthorization(
  params: AppleRevokeParams,
): Promise<AppleRevokeResult> {
  const code = (params.authorizationCode ?? '').trim();

  // Explicit TN3194 manual fallback when a usable Apple credential is
  // unavailable (e.g., deleting from Android/Web or after acknowledging manual
  // revocation instructions).
  if (!code && params.allowManualFallback) {
    return { revoked: false, manualRevokeRequired: true };
  }

  const clientId =
    Deno.env.get('APPLE_CLIENT_ID')?.trim() || DEFAULT_APPLE_CLIENT_ID;
  const teamId = Deno.env.get('APPLE_TEAM_ID')?.trim() ?? '';
  const keyId = Deno.env.get('APPLE_KEY_ID')?.trim() ?? '';
  const privateKeyPem = Deno.env.get('APPLE_PRIVATE_KEY')?.trim() ?? '';

  if (!teamId || !keyId || !privateKeyPem) {
    throw new AppleRevokeError(
      503,
      'Automatic Sign in with Apple revocation is not configured on the server. ' +
        'You can still delete your BookFort account and disconnect BookFort manually in Apple Account settings.',
      'apple_revoke_unavailable',
    );
  }

  if (!code) {
    throw new AppleRevokeError(
      400,
      'Sign in with Apple confirmation is required to revoke your Apple authorization before deleting this account.',
      'apple_reauth_required',
    );
  }

  const expectedSub = (params.expectedAppleSub ?? '').trim();
  if (!expectedSub) {
    throw new AppleRevokeError(
      403,
      'Could not determine the Apple ID linked to this BookFort account.',
      'apple_identity_mismatch',
    );
  }

  const clientSecret = await buildAppleClientSecret({
    clientId,
    teamId,
    keyId,
    privateKeyPem,
  });

  // 1. Exchange authorization_code for refresh_token / access_token + id_token.
  const tokenBody = new URLSearchParams({
    client_id: clientId,
    client_secret: clientSecret,
    code,
    grant_type: 'authorization_code',
  });
  const tokenResp = await fetch(`${APPLE_ISSUER}/auth/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: tokenBody.toString(),
  });
  if (!tokenResp.ok) {
    const errText = await tokenResp.text().catch(() => '');
    console.error(
      `[delete-account] Apple token exchange failed (${tokenResp.status}): ${errText}`,
    );
    throw new AppleRevokeError(
      502,
      'Could not verify Sign in with Apple authorization. Please try again.',
      'apple_token_exchange_failed',
    );
  }

  const tokenJson = (await tokenResp.json()) as {
    refresh_token?: string;
    access_token?: string;
    id_token?: string;
  };
  if (!tokenJson.id_token) {
    throw new AppleRevokeError(
      502,
      'Apple did not return an identity token to verify this account.',
      'apple_token_invalid',
    );
  }

  // 2. Verify the Apple id_token cryptographically and confirm it belongs to
  //    the exact Apple identity linked to this BookFort account BEFORE revoking.
  const { sub: tokenSub } = await verifyAppleIdToken(
    tokenJson.id_token,
    clientId,
  );
  if (tokenSub !== expectedSub) {
    console.warn(
      '[delete-account] Refusing Apple revocation: credential sub does not match linked Apple identity.',
    );
    throw new AppleRevokeError(
      403,
      'The Sign in with Apple credential does not match the Apple ID linked to this BookFort account.',
      'apple_identity_mismatch',
    );
  }

  const tokenToRevoke = tokenJson.refresh_token ?? tokenJson.access_token;
  const tokenTypeHint = tokenJson.refresh_token
    ? 'refresh_token'
    : 'access_token';
  if (!tokenToRevoke) {
    throw new AppleRevokeError(
      502,
      'Apple did not return a revocable token. Please try again.',
      'apple_token_invalid',
    );
  }

  // 3. Revoke the verified token at Apple.
  const revokeBody = new URLSearchParams({
    client_id: clientId,
    client_secret: clientSecret,
    token: tokenToRevoke,
    token_type_hint: tokenTypeHint,
  });
  const revokeResp = await fetch(`${APPLE_ISSUER}/auth/revoke`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: revokeBody.toString(),
  });
  if (!revokeResp.ok) {
    const errText = await revokeResp.text().catch(() => '');
    console.error(
      `[delete-account] Apple token revoke failed (${revokeResp.status}): ${errText}`,
    );
    throw new AppleRevokeError(
      502,
      'Could not revoke Sign in with Apple authorization. Please try again.',
      'apple_revoke_failed',
    );
  }

  return { revoked: true, manualRevokeRequired: false };
}
