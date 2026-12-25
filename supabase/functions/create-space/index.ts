import { loadEnv } from "../_shared/env.ts";
import {
  deriveInviteVerifier,
  deriveRecoveryVerifier,
  generateInvitationCode,
  generateRecoveryCode,
  mintDeviceJwt,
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

interface CreateSpaceBody {
  publicKey?: string;
  e2eePublicKey?: string;
  deviceLabel?: string;
  // Optional client-side encrypted E2EE key bundle (Option A).
  // If client wants the recovery code to also derive a backup encryption key,
  // client sends it after creating space via regenerate-recovery, OR passes
  // encryptedKeyBundle generated for a client-supplied recovery code.
  // Here server generates the high-entropy recovery code and returns it ONCE.
  encryptedKeyBundle?: string | null;
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const supabase = createAdminClient(env);
    const ip = getClientIp(req);

    // Rate-limit space creation per IP (5 per hour, 15 min lockout).
    const limited = await enforceRateLimit(supabase, `create-space:${ip}`, 5, 3600, 900);
    if (limited) return limited;

    const body = await parseJsonBody<CreateSpaceBody>(req);
    if (
      !body ||
      !isNonEmptyString(body.publicKey, 1024) ||
      !isNonEmptyString(body.e2eePublicKey, 512)
    ) {
      return errorResponse(
        "INVALID_REQUEST",
        "Device signing publicKey and e2eePublicKey are required.",
        400,
      );
    }

    const deviceLabel = isNonEmptyString(body.deviceLabel, 64)
      ? body.deviceLabel.trim()
      : "Owner Android device";

    const invitationCode = generateInvitationCode();
    const recoveryCode = generateRecoveryCode();
    const inviteVerifier = await deriveInviteVerifier(invitationCode, env.invitePepper);
    const { lookupId, verifier: recoveryVerifier } = await deriveRecoveryVerifier(
      recoveryCode,
      env.recoveryPepper,
    );

    const inviteExpiresAt = new Date(
      Date.now() + env.invitationExpiryHours * 3600 * 1000,
    ).toISOString();

    const { data, error } = await supabase.rpc("create_private_space_tx", {
      p_public_key: body.publicKey.trim(),
      p_e2ee_public_key: body.e2eePublicKey.trim(),
      p_device_label: deviceLabel,
      p_invite_verifier: inviteVerifier,
      p_invite_expires_at: inviteExpiresAt,
      p_recovery_lookup_id: lookupId,
      p_recovery_verifier: recoveryVerifier,
      p_encrypted_key_bundle: body.encryptedKeyBundle ?? null,
    });

    if (error || !data || data.length === 0) {
      return errorResponse("CREATE_SPACE_FAILED", "Could not create private space.", 500);
    }

    const row = data[0];
    const jwt = await mintDeviceJwt(
      {
        deviceId: row.device_id,
        privateSpaceId: row.private_space_id,
        participantSlot: "owner",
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

    // Raw invitationCode and recoveryCode are returned ONCE over TLS and never logged or stored.
    return jsonResponse(
      {
        privateSpaceId: row.private_space_id,
        deviceId: row.device_id,
        participantSlot: row.participant_slot,
        authEpoch: row.auth_epoch,
        sessionToken: jwt.token,
        sessionExpiresAt: jwt.expiresAt,
        invitationCode,
        invitationExpiresAt: row.invitation_expires_at,
        recoveryCode,
      },
      201,
    );
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to create private space.", 500);
  }
});
