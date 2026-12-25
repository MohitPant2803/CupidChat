import { loadEnv } from "../_shared/env.ts";
import { generateChallengeNonce, sha256Hex } from "../_shared/crypto.ts";
import {
  errorResponse,
  getClientIp,
  handlePreflight,
  isNonEmptyString,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient, enforceRateLimit } from "../_shared/supabase.ts";

const ALLOWED_PURPOSES = new Set(["device_auth", "recovery", "joint_recovery_approve"]);

interface ChallengeBody {
  deviceId?: string | null;
  purpose?: string;
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const supabase = createAdminClient(env);
    const ip = getClientIp(req);

    const limited = await enforceRateLimit(supabase, `challenge:${ip}`, 30, 60, 120);
    if (limited) return limited;

    const body = await parseJsonBody<ChallengeBody>(req);
    const purpose = body?.purpose ?? "device_auth";
    if (!ALLOWED_PURPOSES.has(purpose)) {
      return errorResponse("INVALID_PURPOSE", "Unsupported challenge purpose.", 400);
    }

    const deviceId = purpose === "recovery" ? null : body?.deviceId;
    if (purpose !== "recovery" && !isNonEmptyString(deviceId, 64)) {
      return errorResponse("INVALID_REQUEST", "deviceId is required.", 400);
    }

    const nonce = generateChallengeNonce();
    const nonceHash = await sha256Hex(`cupidchat:nonce:v1:${nonce}`);

    const { data: expiresAt, error } = await supabase.rpc("create_auth_challenge", {
      p_nonce_hash: nonceHash,
      p_device_id: deviceId ?? null,
      p_purpose: purpose,
      p_ttl_seconds: 60,
    });

    if (error) {
      return errorResponse("CHALLENGE_FAILED", "Could not issue auth challenge.", 500);
    }

    return jsonResponse({ nonce, purpose, expiresAt });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to issue challenge.", 500);
  }
});
