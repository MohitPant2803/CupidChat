// Pure Web Crypto helpers for CupidChat Edge Functions (zero external deps).
// Compatible with both Deno (Supabase Edge Functions) and Node 22 (unit tests).

const CROCKFORD_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const encoder = new TextEncoder();

export function base64UrlEncode(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function base64UrlDecode(input: string): Uint8Array {
  const padded = input.replace(/-/g, "+").replace(/_/g, "/");
  const padLen = (4 - (padded.length % 4)) % 4;
  const binary = atob(padded + "=".repeat(padLen));
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

export function base64Decode(input: string): Uint8Array {
  const binary = atob(input.trim());
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    out[i] = binary.charCodeAt(i);
  }
  return out;
}

export function hexEncode(bytes: Uint8Array): string {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

export function timingSafeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}

/** Generate N unbiased Crockford Base32 characters using CSPRNG. */
export function randomCrockford(length: number): string {
  // 32 symbols divides 256 evenly — zero modulo bias.
  const bytes = new Uint8Array(length);
  crypto.getRandomValues(bytes);
  let out = "";
  for (let i = 0; i < length; i++) {
    out += CROCKFORD_ALPHABET[bytes[i] & 31];
  }
  return out;
}

/** Group a code string into 4-char chunks separated by dashes. */
export function formatGrouped(raw: string, groupSize = 4): string {
  const groups: string[] = [];
  for (let i = 0; i < raw.length; i += groupSize) {
    groups.push(raw.slice(i, i + groupSize));
  }
  return groups.join("-");
}

/** Normalize Crockford Base32 input (case-insensitive, O->0, I/L->1, strip separators). */
export function normalizeCrockford(input: string): string {
  return input
    .toUpperCase()
    .replace(/[\s-]/g, "")
    .replace(/O/g, "0")
    .replace(/[IL]/g, "1");
}

/** Generate a single-use invitation code: 16 chars (80 bits of entropy). */
export function generateInvitationCode(): string {
  return formatGrouped(randomCrockford(16), 4);
}

/**
 * Generate a high-entropy recovery code: 32 chars total (160 bits):
 *   - First 8 chars: non-secret lookup prefix (keyed HMAC in DB for O(1) lookup)
 *   - Remaining 24 chars: secret portion (120 bits entropy, PBKDF2-SHA256 hardened)
 * Prefixed with "RC-" so it is visually & structurally distinct from invitations.
 */
export function generateRecoveryCode(): string {
  const full = randomCrockford(32);
  return `RC-${formatGrouped(full, 4)}`;
}

export function parseRecoveryCode(raw: string): { lookupPrefix: string; fullNormalized: string } | null {
  const trimmed = raw.trim().toUpperCase();
  if (!/^RC[\s-]/.test(trimmed) && !(trimmed.startsWith("RC") && trimmed.replace(/[\s-]/g, "").length === 34)) {
    return null;
  }
  const compact = trimmed.replace(/[\s-]/g, "");
  const body = compact.slice(2);
  const normalized = normalizeCrockford(body);
  if (normalized.length !== 32) return null;
  if (!/^[0-9A-HJKMNP-TV-Z]{32}$/.test(normalized)) return null;
  return { lookupPrefix: normalized.slice(0, 8), fullNormalized: normalized };
}

export function parseInvitationCode(raw: string): string | null {
  const trimmed = raw.trim().toUpperCase();
  // Explicitly reject recovery codes entered in the invitation field.
  if (/^RC[\s-]/.test(trimmed) || trimmed.replace(/[\s-]/g, "").length === 34) return null;
  const normalized = normalizeCrockford(trimmed);
  if (normalized.length !== 16) return null;
  if (!/^[0-9A-HJKMNP-TV-Z]{16}$/.test(normalized)) return null;
  return normalized;
}

export async function sha256Hex(input: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(input));
  return hexEncode(new Uint8Array(digest));
}

export async function hmacSha256Bytes(key: string, data: string): Promise<Uint8Array> {
  const cryptoKey = await crypto.subtle.importKey(
    "raw",
    encoder.encode(key),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", cryptoKey, encoder.encode(data));
  return new Uint8Array(sig);
}

/** Keyed verifier for high-entropy single-use invitation codes. */
export async function deriveInviteVerifier(rawInviteCode: string, pepper: string): Promise<string> {
  const normalized = parseInvitationCode(rawInviteCode);
  if (!normalized) throw new Error("INVALID_INVITE_FORMAT");
  const bytes = await hmacSha256Bytes(pepper, `cupidchat:invite:v1:${normalized}`);
  return hexEncode(bytes);
}

/** Keyed lookup id for O(1) recovery credential fetch (never raw prefix). */
export async function deriveRecoveryLookupId(lookupPrefix: string, pepper: string): Promise<string> {
  const bytes = await hmacSha256Bytes(pepper, `cupidchat:recovery-lookup:v1:${lookupPrefix}`);
  return hexEncode(bytes);
}

const PBKDF2_ITERATIONS = 210_000;

/**
 * Hardened recovery code verifier:
 *   1. Key with server-side HMAC-SHA256 pepper (`recovery:v1:`)
 *   2. Stretch with PBKDF2-SHA256 (210,000 iterations, random 16-byte salt)
 * Format: `pbkdf2-sha256$<iterations>$<saltHex>$<hashHex>`
 */
export async function deriveRecoveryVerifier(
  rawRecoveryCode: string,
  pepper: string,
): Promise<{ lookupId: string; verifier: string }> {
  const parsed = parseRecoveryCode(rawRecoveryCode);
  if (!parsed) throw new Error("INVALID_RECOVERY_FORMAT");

  const lookupId = await deriveRecoveryLookupId(parsed.lookupPrefix, pepper);
  const salt = new Uint8Array(16);
  crypto.getRandomValues(salt);

  const peppered = await hmacSha256Bytes(pepper, `cupidchat:recovery:v1:${parsed.fullNormalized}`);
  const baseKey = await crypto.subtle.importKey("raw", peppered, "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", hash: "SHA-256", salt, iterations: PBKDF2_ITERATIONS },
    baseKey,
    256,
  );
  const verifier = `pbkdf2-sha256$${PBKDF2_ITERATIONS}$${hexEncode(salt)}$${hexEncode(new Uint8Array(bits))}`;
  return { lookupId, verifier };
}

function hexDecode(hex: string): Uint8Array {
  if (hex.length % 2 !== 0) throw new Error("Invalid hex");
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export async function verifyRecoveryCode(
  rawRecoveryCode: string,
  storedVerifier: string,
  pepper: string,
): Promise<boolean> {
  const parsed = parseRecoveryCode(rawRecoveryCode);
  if (!parsed) return false;
  const parts = storedVerifier.split("$");
  if (parts.length !== 4 || parts[0] !== "pbkdf2-sha256") return false;
  const iterations = Number(parts[1]);
  if (!Number.isInteger(iterations) || iterations < 100_000) return false;

  const salt = hexDecode(parts[2]);
  const expected = hexDecode(parts[3]);
  const peppered = await hmacSha256Bytes(pepper, `cupidchat:recovery:v1:${parsed.fullNormalized}`);
  const baseKey = await crypto.subtle.importKey("raw", peppered, "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", hash: "SHA-256", salt, iterations },
    baseKey,
    expected.length * 8,
  );
  return timingSafeEqual(new Uint8Array(bits), expected);
}

/** Generate a random 32-byte base64url challenge nonce. */
export function generateChallengeNonce(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return base64UrlEncode(bytes);
}

/**
 * Verify an ECDSA P-256 / SHA-256 signature from Android Keystore.
 * - `publicKeySpkiB64`: base64 DER SubjectPublicKeyInfo
 * - `signatureB64`: base64 IEEE P1363 (64-byte raw r||s) OR DER signature
 */
export async function verifyDeviceSignature(
  publicKeySpkiB64: string,
  message: string,
  signatureB64: string,
): Promise<boolean> {
  try {
    const spki = base64Decode(publicKeySpkiB64);
    const key = await crypto.subtle.importKey(
      "spki",
      spki,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["verify"],
    );
    const sigBytes = base64Decode(signatureB64);
    const rawSig = sigBytes.length === 64 ? sigBytes : derToP1363(sigBytes, 32);
    if (!rawSig) return false;
    return await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      rawSig,
      encoder.encode(message),
    );
  } catch {
    return false;
  }
}

/** Convert ASN.1 DER ECDSA signature (Android Keystore default) into IEEE P1363 r||s. */
function derToP1363(der: Uint8Array, partLen: number): Uint8Array | null {
  try {
    let offset = 0;
    if (der[offset++] !== 0x30) return null;
    let seqLen = der[offset++];
    if (seqLen & 0x80) {
      const lenBytes = seqLen & 0x7f;
      seqLen = 0;
      for (let i = 0; i < lenBytes; i++) seqLen = (seqLen << 8) | der[offset++];
    }
    if (der[offset++] !== 0x02) return null;
    const rLen = der[offset++];
    const r = der.slice(offset, offset + rLen);
    offset += rLen;

    if (der[offset++] !== 0x02) return null;
    const sLen = der[offset++];
    const s = der.slice(offset, offset + sLen);

    const out = new Uint8Array(partLen * 2);
    const rTrim = r[0] === 0 && r.length > partLen ? r.slice(1) : r;
    const sTrim = s[0] === 0 && s.length > partLen ? s.slice(1) : s;
    if (rTrim.length > partLen || sTrim.length > partLen) return null;
    out.set(rTrim, partLen - rTrim.length);
    out.set(sTrim, partLen * 2 - sTrim.length);
    return out;
  } catch {
    return null;
  }
}

export interface DeviceJwtClaims {
  deviceId: string;
  privateSpaceId: string;
  participantSlot: "owner" | "partner";
  authEpoch: number;
  issuer: string;
  ttlSeconds: number;
}

/**
 * Mint a short-lived Supabase-compatible custom device JWT.
 * Prefers ES256 (ECC P-256 JWK, modern Supabase 2026 standard); falls back to
 * HS256 only when explicitly configured on older projects.
 */
export async function mintDeviceJwt(
  claims: DeviceJwtClaims,
  signing: {
    privateJwk?: JsonWebKey | null;
    kid?: string | null;
    legacySecret?: string | null;
  },
): Promise<{ token: string; expiresAt: string }> {
  const nowSec = Math.floor(Date.now() / 1000);
  const expSec = nowSec + claims.ttlSeconds;

  const payload = {
    iss: claims.issuer,
    aud: "authenticated",
    role: "authenticated",
    sub: claims.deviceId,
    private_space_id: claims.privateSpaceId,
    participant_slot: claims.participantSlot,
    auth_epoch: claims.authEpoch,
    iat: nowSec,
    exp: expSec,
  };

  if (signing.privateJwk) {
    const header: Record<string, string> = { alg: "ES256", typ: "JWT" };
    if (signing.kid) header.kid = signing.kid;
    const encodedHeader = base64UrlEncode(encoder.encode(JSON.stringify(header)));
    const encodedPayload = base64UrlEncode(encoder.encode(JSON.stringify(payload)));
    const signingInput = `${encodedHeader}.${encodedPayload}`;

    // Strip key_ops so strict Web Crypto runtimes accept JWKs carrying ["sign","verify"].
    const { key_ops: _unusedKeyOps, ...cleanPrivateJwk } = signing.privateJwk;
    const key = await crypto.subtle.importKey(
      "jwk",
      cleanPrivateJwk,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["sign"],
    );
    const sig = await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      encoder.encode(signingInput),
    );
    return {
      token: `${signingInput}.${base64UrlEncode(new Uint8Array(sig))}`,
      expiresAt: new Date(expSec * 1000).toISOString(),
    };
  }

  if (signing.legacySecret) {
    const header = { alg: "HS256", typ: "JWT" };
    const encodedHeader = base64UrlEncode(encoder.encode(JSON.stringify(header)));
    const encodedPayload = base64UrlEncode(encoder.encode(JSON.stringify(payload)));
    const signingInput = `${encodedHeader}.${encodedPayload}`;

    const key = await crypto.subtle.importKey(
      "raw",
      encoder.encode(signing.legacySecret),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"],
    );
    const sig = await crypto.subtle.sign("HMAC", key, encoder.encode(signingInput));
    return {
      token: `${signingInput}.${base64UrlEncode(new Uint8Array(sig))}`,
      expiresAt: new Date(expSec * 1000).toISOString(),
    };
  }

  throw new Error("NO_JWT_SIGNING_KEY_CONFIGURED");
}
