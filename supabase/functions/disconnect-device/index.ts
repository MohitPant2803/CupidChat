import { loadEnv } from "../_shared/env.ts";
import { sha256Hex, verifyDeviceSignature } from "../_shared/crypto.ts";
import {
  errorResponse,
  handlePreflight,
  isNonEmptyString,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient } from "../_shared/supabase.ts";

interface DisconnectBody {
  deviceId?: string;
  nonce?: string;
  signature?: string;
  lockSpace?: boolean;
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const supabase = createAdminClient(env);

    const body = await parseJsonBody<DisconnectBody>(req);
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
    const { data: consumed } = await supabase.rpc("consume_auth_challenge", {
      p_nonce_hash: nonceHash,
      p_device_id: body.deviceId,
      p_purpose: "device_auth",
    });
    if (!consumed) {
      return errorResponse("INVALID_CHALLENGE", "Challenge expired or already used.", 401);
    }

    const { data: device } = await supabase
      .from("authorized_devices")
      .select("id, public_key, device_status, revoked_at")
      .eq("id", body.deviceId)
      .maybeSingle();

    if (!device || device.device_status !== "active" || device.revoked_at !== null) {
      return errorResponse("DEVICE_REVOKED", "This device is already revoked.", 403);
    }

    const signingPayload = `cupidchat:disconnect:v1:${body.deviceId}:${body.nonce}`;
    const valid = await verifyDeviceSignature(device.public_key, signingPayload, body.signature);
    if (!valid) {
      return errorResponse("INVALID_SIGNATURE", "Signature verification failed.", 401);
    }

    const { error } = await supabase.rpc("disconnect_device_tx", {
      p_device_id: device.id,
      p_lock_space: body.lockSpace ?? true,
    });

    if (error) {
      return errorResponse("DISCONNECT_FAILED", "Could not disconnect device.", 500);
    }

    return jsonResponse({ disconnected: true, spaceLocked: body.lockSpace ?? true });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to disconnect device.", 500);
  }
});
