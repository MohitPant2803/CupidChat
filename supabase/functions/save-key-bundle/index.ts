import { loadEnv } from "../_shared/env.ts";
import { sha256Hex, verifyDeviceSignature } from "../_shared/crypto.ts";
import {
  errorResponse,
  handlePreflight,
  isNonEmptyString,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient, enforceRateLimit } from "../_shared/supabase.ts";

interface SaveBundleBody {
  deviceId?: string;
  nonce?: string;
  signature?: string;
  encryptedKeyBundle?: string;
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const supabase = createAdminClient(env);

    const body = await parseJsonBody<SaveBundleBody>(req);
    if (
      !body ||
      !isNonEmptyString(body.deviceId, 64) ||
      !isNonEmptyString(body.nonce, 128) ||
      !isNonEmptyString(body.signature, 512) ||
      !isNonEmptyString(body.encryptedKeyBundle, 8192)
    ) {
      return errorResponse(
        "INVALID_REQUEST",
        "deviceId, nonce, signature, and encryptedKeyBundle are required.",
        400,
      );
    }

    const limited = await enforceRateLimit(supabase, `save-bundle:${body.deviceId}`, 10, 3600, 900);
    if (limited) return limited;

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
      return errorResponse("DEVICE_REVOKED", "This device is no longer authorized.", 403);
    }

    const signingPayload = `cupidchat:save_key_bundle:v1:${body.deviceId}:${body.nonce}`;
    const valid = await verifyDeviceSignature(device.public_key, signingPayload, body.signature);
    if (!valid) {
      return errorResponse("INVALID_SIGNATURE", "Signature verification failed.", 401);
    }

    const { error } = await supabase.rpc("update_key_bundle_tx", {
      p_device_id: device.id,
      p_encrypted_key_bundle: body.encryptedKeyBundle,
    });
    if (error) {
      return errorResponse("SAVE_BUNDLE_FAILED", "Could not save encrypted key bundle.", 500);
    }

    return jsonResponse({ saved: true });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to save key bundle.", 500);
  }
});
