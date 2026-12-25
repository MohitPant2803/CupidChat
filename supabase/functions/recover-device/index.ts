import { loadEnv } from "../_shared/env.ts";
import {
  deriveRecoveryLookupId,
  mintDeviceJwt,
  parseRecoveryCode,
  sha256Hex,
  verifyDeviceSignature,
  verifyRecoveryCode,
} from "../_shared/crypto.ts";
import {
  errorResponse,
  getClientIp,
  handlePreflight,
  isNonEmptyString,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient, enforceRateLimit } from "../_shared/supabase.ts";

interface RecoverBody {
  recoveryCode?: string;
  nonce?: string;
  signature?: string;
  publicKey?: string;
  e2eePublicKey?: string;
  deviceLabel?: string;
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const supabase = createAdminClient(env);
    const ip = getClientIp(req);

    // Strict throttling: 5 recovery attempts per 15 min per IP -> 1 hour lockout.
    const ipLimited = await enforceRateLimit(supabase, `recover-ip:${ip}`, 5, 900, 3600);
    if (ipLimited) return ipLimited;

    const body = await parseJsonBody<RecoverBody>(req);
    if (
      !body ||
      !isNonEmptyString(body.recoveryCode, 96) ||
      !isNonEmptyString(body.nonce, 128) ||
      !isNonEmptyString(body.signature, 512) ||
      !isNonEmptyString(body.publicKey, 1024) ||
      !isNonEmptyString(body.e2eePublicKey, 512)
    ) {
      return errorResponse(
        "INVALID_REQUEST",
        "recoveryCode, nonce, signature, publicKey, and e2eePublicKey are required.",
        400,
      );
    }

    // 1. Validate format strictly (rejects invitation codes).
    const parsed = parseRecoveryCode(body.recoveryCode);
    if (!parsed) {
      return errorResponse("INVALID_RECOVERY_CODE", "Recovery code is invalid.", 401);
    }

    // 2. Replay protection: consume single-use challenge nonce.
    const nonceHash = await sha256Hex(`cupidchat:nonce:v1:${body.nonce}`);
    const { data: consumed, error: consumeErr } = await supabase.rpc("consume_auth_challenge", {
      p_nonce_hash: nonceHash,
      p_device_id: null,
      p_purpose: "recovery",
    });
    if (consumeErr || !consumed) {
      return errorResponse("INVALID_CHALLENGE", "Recovery challenge expired or already used.", 401);
    }

    // 3. Verify proof-of-possession of the new device's private key.
    const proofPayload = `cupidchat:recovery:v1:${body.nonce}:${body.e2eePublicKey.trim()}`;
    const validSig = await verifyDeviceSignature(body.publicKey.trim(), proofPayload, body.signature);
    if (!validSig) {
      return errorResponse("INVALID_SIGNATURE", "New device key proof failed.", 401);
    }

    // 4. O(1) lookup by keyed prefix hash + per-credential throttle.
    const lookupId = await deriveRecoveryLookupId(parsed.lookupPrefix, env.recoveryPepper);
    const credLimited = await enforceRateLimit(supabase, `recover-lookup:${lookupId}`, 5, 900, 3600);
    if (credLimited) return credLimited;

    const { data: cred, error: credErr } = await supabase
      .from("recovery_credentials")
      .select("id, recovery_verifier, revoked_at")
      .eq("lookup_id", lookupId)
      .is("revoked_at", null)
      .maybeSingle();

    if (credErr || !cred) {
      return errorResponse("INVALID_RECOVERY_CODE", "Recovery code is invalid.", 401);
    }

    // 5. Hardened constant-time PBKDF2-SHA256 verification.
    const ok = await verifyRecoveryCode(body.recoveryCode, cred.recovery_verifier, env.recoveryPepper);
    if (!ok) {
      return errorResponse("INVALID_RECOVERY_CODE", "Recovery code is invalid.", 401);
    }

    // 6. Atomically revoke old device, register replacement, preserve space & history.
    const deviceLabel = isNonEmptyString(body.deviceLabel, 64)
      ? body.deviceLabel.trim()
      : "Replacement Android device";

    const { data, error } = await supabase.rpc("recover_device_tx", {
      p_recovery_credential_id: cred.id,
      p_public_key: body.publicKey.trim(),
      p_e2ee_public_key: body.e2eePublicKey.trim(),
      p_device_label: deviceLabel,
    });

    if (error || !data || data.length === 0) {
      return errorResponse("RECOVERY_FAILED", "Could not complete device recovery.", 500);
    }

    const row = data[0];
    const jwt = await mintDeviceJwt(
      {
        deviceId: row.device_id,
        privateSpaceId: row.private_space_id,
        participantSlot: row.participant_slot,
        authEpoch: row.auth_epoch,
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
      privateSpaceId: row.private_space_id,
      deviceId: row.device_id,
      participantSlot: row.participant_slot,
      authEpoch: row.auth_epoch,
      encryptedKeyBundle: row.encrypted_key_bundle,
      peerConnected: row.peer_connected,
      sessionToken: jwt.token,
      sessionExpiresAt: jwt.expiresAt,
      notice: "Your previous device has been revoked. Locally cached data on the old device may not be recoverable.",
    });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to process recovery request.", 500);
  }
});
