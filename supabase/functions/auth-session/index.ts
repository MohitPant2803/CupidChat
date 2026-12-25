import { loadEnv } from "../_shared/env.ts";
import { mintDeviceJwt, sha256Hex, verifyDeviceSignature } from "../_shared/crypto.ts";
import {
  errorResponse,
  getClientIp,
  handlePreflight,
  isNonEmptyString,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient, enforceRateLimit } from "../_shared/supabase.ts";

interface AuthSessionBody {
  deviceId?: string;
  nonce?: string;
  signature?: string;
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const supabase = createAdminClient(env);
    const ip = getClientIp(req);

    const limited = await enforceRateLimit(supabase, `auth-session:${ip}`, 20, 60, 300);
    if (limited) return limited;

    const body = await parseJsonBody<AuthSessionBody>(req);
    if (
      !body ||
      !isNonEmptyString(body.deviceId, 64) ||
      !isNonEmptyString(body.nonce, 128) ||
      !isNonEmptyString(body.signature, 512)
    ) {
      return errorResponse(
        "INVALID_REQUEST",
        "deviceId, nonce, and signature are required.",
        400,
      );
    }

    const nonceHash = await sha256Hex(`cupidchat:nonce:v1:${body.nonce}`);
    const { data: consumed, error: consumeErr } = await supabase.rpc("consume_auth_challenge", {
      p_nonce_hash: nonceHash,
      p_device_id: body.deviceId,
      p_purpose: "device_auth",
    });

    if (consumeErr || !consumed) {
      return errorResponse("INVALID_CHALLENGE", "Challenge expired or already used.", 401);
    }

    const { data: device, error: devErr } = await supabase
      .from("authorized_devices")
      .select("id, private_space_id, participant_slot, public_key, device_status, auth_epoch, revoked_at")
      .eq("id", body.deviceId)
      .maybeSingle();

    if (devErr || !device || device.device_status !== "active" || device.revoked_at !== null) {
      return errorResponse("DEVICE_REVOKED", "This device is no longer authorized.", 403);
    }

    const signingPayload = `cupidchat:device_auth:v1:${body.deviceId}:${body.nonce}`;
    const valid = await verifyDeviceSignature(device.public_key, signingPayload, body.signature);
    if (!valid) {
      return errorResponse("INVALID_SIGNATURE", "Device signature verification failed.", 401);
    }

    await supabase
      .from("authorized_devices")
      .update({ last_seen_at: new Date().toISOString() })
      .eq("id", device.id);

    const jwt = await mintDeviceJwt(
      {
        deviceId: device.id,
        privateSpaceId: device.private_space_id,
        participantSlot: device.participant_slot,
        authEpoch: device.auth_epoch,
        issuer: env.customJwtIssuer,
        ttlSeconds: env.jwtTtlSeconds,
      },
      {
        privateJwk: env.customJwtPrivateJwk,
        kid: env.customJwtKid,
        legacySecret: env.legacyJwtSecret,
      },
    );

    return jsonResponse({
      privateSpaceId: device.private_space_id,
      deviceId: device.id,
      participantSlot: device.participant_slot,
      authEpoch: device.auth_epoch,
      sessionToken: jwt.token,
      sessionExpiresAt: jwt.expiresAt,
    });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to authenticate device.", 500);
  }
});
