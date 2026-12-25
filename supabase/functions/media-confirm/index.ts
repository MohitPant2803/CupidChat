import { loadEnv } from "../_shared/env.ts";
import { authenticateActiveDevice } from "../_shared/auth.ts";
import {
  errorResponse,
  handlePreflight,
  isNonEmptyString,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient } from "../_shared/supabase.ts";

const ALLOWED_TYPES = new Set(["photo", "video", "voice_note", "sticker"]);

interface ConfirmBody {
  messageId?: string;
  storagePath?: string;
  fileType?: string;
  fileSize?: number;
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const supabase = createAdminClient(env);
    const device = await authenticateActiveDevice(req, supabase, env);
    if (!device) {
      return errorResponse("UNAUTHORIZED", "Active authorized device required.", 401);
    }

    const body = await parseJsonBody<ConfirmBody>(req);
    if (
      !body ||
      !isNonEmptyString(body.messageId, 64) ||
      !isNonEmptyString(body.storagePath, 256) ||
      !body.fileType ||
      !ALLOWED_TYPES.has(body.fileType) ||
      typeof body.fileSize !== "number" ||
      body.fileSize <= 0
    ) {
      return errorResponse("INVALID_REQUEST", "Invalid media confirmation payload.", 400);
    }

    if (!body.storagePath.startsWith(`${device.privateSpaceId}/`)) {
      return errorResponse("FORBIDDEN", "Storage path does not match your private space.", 403);
    }

    // Separate retention policy for voice notes vs photos/videos (0 = keep permanently).
    let retentionHours = 0;
    if (body.fileType === "photo" || body.fileType === "video") {
      retentionHours = Math.max(0, env.photoVideoExpiryHours);
    } else if (body.fileType === "voice_note") {
      retentionHours = Math.max(0, env.voiceNoteRetentionDays * 24);
    }

    const { data, error } = await supabase.rpc("register_media_file_tx", {
      p_device_id: device.deviceId,
      p_message_id: body.messageId,
      p_storage_path: body.storagePath,
      p_file_type: body.fileType,
      p_file_size: Math.round(body.fileSize),
      p_retention_hours: retentionHours,
    });

    if (error || !data || data.length === 0) {
      return errorResponse("CONFIRM_FAILED", "Could not register uploaded media.", 500);
    }

    return jsonResponse({
      mediaId: data[0].id,
      uploadedAt: data[0].uploaded_at,
      expiresAt: data[0].expires_at, // null when stored permanently
    });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to confirm media upload.", 500);
  }
});
