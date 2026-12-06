export interface VerifiedAppleClaims {
  sub: string;
  email?: string;
  emailVerified?: boolean;
}

interface AppleJwk extends JsonWebKey {
  kid: string;
  alg?: string;
  use?: string;
}

let cachedAppleKeys: { keys: AppleJwk[]; fetchedAt: number } | null = null;

async function getApplePublicKeys(): Promise<AppleJwk[]> {
  const now = Date.now();
  if (cachedAppleKeys && now - cachedAppleKeys.fetchedAt < 3_600_000) {
    return cachedAppleKeys.keys;
  }
  const res = await fetch('https://appleid.apple.com/auth/keys');
  if (!res.ok) throw new Error('Failed to fetch Apple public keys');
  const data = (await res.json()) as { keys: AppleJwk[] };
  cachedAppleKeys = { keys: data.keys || [], fetchedAt: now };
  return cachedAppleKeys.keys;
}

function base64UrlToUint8Array(input: string): Uint8Array {
  const padded = input.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(input.length / 4) * 4, '=');
  const bin = atob(padded);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

function uint8ArrayToBase64Url(bytes: Uint8Array): string {
  let bin = '';
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export async function verifyAppleIdentityToken(
  identityToken: string,
  expectedAudience: string,
): Promise<VerifiedAppleClaims> {
  const parts = identityToken.split('.');
  if (parts.length !== 3) throw new Error('Invalid Apple identity token format');

  const [headerB64, payloadB64, signatureB64] = parts;
  const header = JSON.parse(new TextDecoder().decode(base64UrlToUint8Array(headerB64))) as {
    kid?: string;
    alg?: string;
  };
  const payload = JSON.parse(new TextDecoder().decode(base64UrlToUint8Array(payloadB64))) as {
    iss?: string;
    aud?: string;
    exp?: number;
    sub?: string;
    email?: string;
    email_verified?: boolean | string;
  };

  if (payload.iss !== 'https://appleid.apple.com') {
    throw new Error('Invalid Apple token issuer');
  }
  if (expectedAudience && payload.aud !== expectedAudience) {
    throw new Error('Apple token audience mismatch');
  }
  const nowSec = Math.floor(Date.now() / 1000);
  if (!payload.exp || payload.exp < nowSec - 60) {
    throw new Error('Apple token expired');
  }
  if (!payload.sub) {
    throw new Error('Apple token missing subject');
  }

  let keys = await getApplePublicKeys();
  let jwk = keys.find((k) => k.kid === header.kid);
  if (!jwk) {
    cachedAppleKeys = null;
    keys = await getApplePublicKeys();
    jwk = keys.find((k) => k.kid === header.kid);
  }
  if (!jwk) {
    throw new Error('Matching Apple signing key not found');
  }

  const cryptoKey = await crypto.subtle.importKey(
    'jwk',
    jwk,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['verify'],
  );

  const signingInput = new TextEncoder().encode(`${headerB64}.${payloadB64}`);
  const signature = base64UrlToUint8Array(signatureB64);
  const valid = await crypto.subtle.verify('RSASSA-PKCS1-v1_5', cryptoKey, signature, signingInput);
  if (!valid) {
    throw new Error('Invalid Apple token signature');
  }

  return {
    sub: payload.sub,
    email: payload.email,
    emailVerified: payload.email_verified === true || payload.email_verified === 'true',
  };
}

export function generateRandomBase64Url(byteLength = 32): string {
  return uint8ArrayToBase64Url(crypto.getRandomValues(new Uint8Array(byteLength)));
}

export async function sha256Base64Url(input: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(input));
  return uint8ArrayToBase64Url(new Uint8Array(digest));
}
