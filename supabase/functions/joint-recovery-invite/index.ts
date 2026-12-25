import { loadEnv } from "../_shared/env.ts";
import {
  deriveInviteVerifier,
  generateInvitationCode,
  sha256Hex,
  verifyDeviceSignature,
} from "../_shared/crypto.ts";
import {
  errorResponse,
  handlePreflight,
  isNonEmptyString,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient, enforceRateLimit } from "../_shared/supabase.ts";

interface JointRecoveryBody {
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

    const body = await parseJsonBody<JointRecoveryBody>(req);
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

    const limited = await enforceRateLimit(supabase, `joint-rec:${body.deviceId}`, 5, 3600, 1800);
    if (limited) return limited;

    const nonceHash = await sha256Hex(`cupidchat:nonce:v1:${body.nonce}`);
    const { data: consumed } = await supabase.rpc("consume_auth_challenge", {
      p_nonce_hash: nonceHash,
      p_device_id: body.deviceId,
      p_purpose: "joint_recovery_approve",
    });
    if (!consumed) {
      return errorResponse("INVALID_CHALLENGE", "Approval challenge expired or already used.", 401);
    }

    const { data: device } = await supabase
      .from("authorized_devices")
      .select("id, public_key, device_status, revoked_at")
      .eq("id", body.deviceId)
      .maybeSingle();

    if (!device || device.device_status !== "active" || device.revoked_at !== null) {
      return errorResponse("DEVICE_REVOKED", "This device is no longer authorized.", 403);
    }

    const signingPayload = `cupidchat:joint_recovery_approve:v1:${body.deviceId}:${body.nonce}`;
    const valid = await verifyDeviceSignature(device.public_key, signingPayload, body.signature);
    if (!valid) {
      return errorResponse("INVALID_SIGNATURE", "Signature verification failed.", 401);
    }

    const invitationCode = generateInvitationCode();
    const inviteVerifier = await deriveInviteVerifier(invitationCode, env.invitePepper);
    const expiresAt = new Date(
      Date.now() + env.jointRecoveryExpiryMinutes * 60 * 1000,
    ).toISOString();

    const { data, error } = await supabase.rpc("create_joint_recovery_invite_tx", {
      p_approving_device_id: device.id,
      p_invite_verifier: inviteVerifier,
      p_expires_at: expiresAt,
    });

    if (error || !data || data.length === 0) {
      return errorResponse("JOINT_RECOVERY_FAILED", "Could not create replacement invite.", 500);
    }

    return jsonResponse({
      invitationCode,
      targetSlot: data[0].target_slot,
      expiresAt: data[0].expires_at,
    });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to issue joint recovery code.", 500);
  }
});
