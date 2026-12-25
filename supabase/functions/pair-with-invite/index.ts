import { loadEnv } from "../_shared/env.ts";
import {
  deriveInviteVerifier,
  deriveRecoveryVerifier,
  generateRecoveryCode,
  mintDeviceJwt,
  parseInvitationCode,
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

interface PairBody {
  invitationCode?: string;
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

    // Strict brute-force protection: 8 attempts per 15 min per IP -> 30 min lockout.
    const ipLimited = await enforceRateLimit(supabase, `pair-ip:${ip}`, 8, 900, 1800);
    if (ipLimited) return ipLimited;

    const body = await parseJsonBody<PairBody>(req);
    if (
      !body ||
      !isNonEmptyString(body.invitationCode, 64) ||
      !isNonEmptyString(body.publicKey, 1024) ||
      !isNonEmptyString(body.e2eePublicKey, 512)
    ) {
      return errorResponse(
        "INVALID_REQUEST",
        "Invitation code, signing publicKey, and e2eePublicKey are required.",
        400,
      );
    }

    // Reject recovery codes or malformed strings explicitly.
    if (!parseInvitationCode(body.invitationCode)) {
      return errorResponse(
        "INVALID_INVITATION",
        "That invitation code is invalid or formatted incorrectly.",
        400,
      );
    }

    const inviteVerifier = await deriveInviteVerifier(body.invitationCode, env.invitePepper);
    const recoveryCode = generateRecoveryCode();
    const { lookupId, verifier: recoveryVerifier } = await deriveRecoveryVerifier(
      recoveryCode,
      env.recoveryPepper,
    );

    const deviceLabel = isNonEmptyString(body.deviceLabel, 64)
      ? body.deviceLabel.trim()
      : "Partner Android device";

    const { data, error } = await supabase.rpc("claim_invitation_tx", {
      p_code_verifier: inviteVerifier,
      p_public_key: body.publicKey.trim(),
      p_e2ee_public_key: body.e2eePublicKey.trim(),
      p_device_label: deviceLabel,
      p_recovery_lookup_id: lookupId,
      p_recovery_verifier: recoveryVerifier,
      p_encrypted_key_bundle: null,
    });

    if (error || !data || data.length === 0) {
      const msg = error?.message ?? "";
      if (msg.includes("INVITATION_EXPIRED")) {
        return errorResponse("INVITATION_EXPIRED", "This invitation code has expired.", 410);
      }
      if (
        msg.includes("INVITATION_ALREADY_USED") ||
        msg.includes("SPACE_ALREADY_PAIRED") ||
        msg.includes("SLOT_ALREADY_OCCUPIED")
      ) {
        return errorResponse(
          "INVITATION_UNAVAILABLE",
          "This private space is already paired or the invitation was already used.",
          409,
        );
      }
      return errorResponse("INVALID_INVITATION", "Invalid or unavailable invitation code.", 401);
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
      purpose: row.purpose,
      spaceStatus: row.space_status,
      peerConnected: row.peer_connected,
      sessionToken: jwt.token,
      sessionExpiresAt: jwt.expiresAt,
      recoveryCode,
    });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to complete pairing.", 500);
  }
});
