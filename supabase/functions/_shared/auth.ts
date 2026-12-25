// Live JWT verification helper for CupidChat Edge Functions.
// Verifies the cryptographic signature (ES256 JWK or legacy HS256 secret),
// expiry, AND live DB status (device_status = 'active', revoked_at IS NULL,
// matching auth_epoch) so device revocation blocks media access instantly.

import { base64UrlDecode } from "./crypto.ts";
import type { CupidEnv } from "./env.ts";
import { extractBearerToken } from "./http.ts";

const decoder = new TextDecoder();
const encoder = new TextEncoder();

export interface VerifiedDevice {
  deviceId: string;
  privateSpaceId: string;
  participantSlot: "owner" | "partner";
  authEpoch: number;
}

export async function verifyDeviceJwtClaims(
  token: string,
  signing: {
    privateJwk?: JsonWebKey | null;
    legacySecret?: string | null;
  },
): Promise<VerifiedDevice | null> {
  try {
    const parts = token.split(".");
    if (parts.length !== 3) return null;
    const [hB64, pB64, sB64] = parts;
    const header = JSON.parse(decoder.decode(base64UrlDecode(hB64))) as Record<string, unknown>;
    const payload = JSON.parse(decoder.decode(base64UrlDecode(pB64))) as Record<string, unknown>;
    const signingInput = encoder.encode(`${hB64}.${pB64}`);
    const sigBytes = base64UrlDecode(sB64);

    let sigOk = false;
    if (header.alg === "ES256" && signing.privateJwk) {
      // Strip private scalar 'd' to verify with public parameters only.
      const pubJwk: JsonWebKey = {
        kty: signing.privateJwk.kty,
        crv: signing.privateJwk.crv,
        x: signing.privateJwk.x,
        y: signing.privateJwk.y,
        ext: true,
      };
      const pubKey = await crypto.subtle.importKey(
        "jwk",
        pubJwk,
        { name: "ECDSA", namedCurve: "P-256" },
        false,
        ["verify"],
      );
      sigOk = await crypto.subtle.verify(
        { name: "ECDSA", hash: "SHA-256" },
        pubKey,
        sigBytes,
        signingInput,
      );
    } else if (header.alg === "HS256" && signing.legacySecret) {
      const key = await crypto.subtle.importKey(
        "raw",
        encoder.encode(signing.legacySecret),
        { name: "HMAC", hash: "SHA-256" },
        false,
        ["verify"],
      );
      sigOk = await crypto.subtle.verify("HMAC", key, sigBytes, signingInput);
    }
    if (!sigOk) return null;

    const nowSec = Math.floor(Date.now() / 1000);
    if (typeof payload.exp !== "number" || payload.exp <= nowSec) return null;
    if (
      typeof payload.sub !== "string" ||
      typeof payload.private_space_id !== "string" ||
      (payload.participant_slot !== "owner" && payload.participant_slot !== "partner") ||
      typeof payload.auth_epoch !== "number"
    ) {
      return null;
    }

    return {
      deviceId: payload.sub,
      privateSpaceId: payload.private_space_id,
      participantSlot: payload.participant_slot,
      authEpoch: payload.auth_epoch,
    };
  } catch {
    return null;
  }
}

export async function authenticateActiveDevice(
  req: Request,
  // Structural type keeps this module importable in pure Node/Deno tests without npm: specifiers.
  supabase: { from: (table: string) => any },
  env: CupidEnv,
): Promise<VerifiedDevice | null> {
  const token = extractBearerToken(req);
  if (!token) return null;
  const claims = await verifyDeviceJwtClaims(token, {
    privateJwk: env.customJwtPrivateJwk,
    legacySecret: env.legacyJwtSecret,
  });
  if (!claims) return null;

  const { data: device } = await supabase
    .from("authorized_devices")
    .select("id, private_space_id, participant_slot, device_status, auth_epoch, revoked_at")
    .eq("id", claims.deviceId)
    .maybeSingle();

  if (
    !device ||
    device.device_status !== "active" ||
    device.revoked_at !== null ||
    device.private_space_id !== claims.privateSpaceId ||
    device.auth_epoch !== claims.authEpoch
  ) {
    return null;
  }
  return claims;
}
