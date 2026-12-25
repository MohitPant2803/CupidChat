import { loadEnv } from "../_shared/env.ts";
import { authenticateActiveDevice } from "../_shared/auth.ts";
import {
  errorResponse,
  handlePreflight,
  jsonResponse,
  parseJsonBody,
} from "../_shared/http.ts";
import { createAdminClient } from "../_shared/supabase.ts";

const ALLOWED_TYPES = new Set(["photo", "video", "voice_note", "sticker"]);
const MAX_FILE_BYTES = 50 * 1024 * 1024; // 50 MiB

interface UploadUrlBody {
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

    const body = await parseJsonBody<UploadUrlBody>(req);
    if (!body || !body.fileType || !ALLOWED_TYPES.has(body.fileType)) {
      return errorResponse("INVALID_FILE_TYPE", "Unsupported media file type.", 400);
    }
    if (
      typeof body.fileSize !== "number" ||
      !Number.isFinite(body.fileSize) ||
      body.fileSize <= 0 ||
      body.fileSize > MAX_FILE_BYTES
    ) {
      return errorResponse(
        "INVALID_FILE_SIZE",
        "Encrypted file size must be between 1 byte and 50 MiB.",
        400,
      );
    }

    const objectId = crypto.randomUUID();
    const storagePath = `${device.privateSpaceId}/${objectId}.enc`;

    const { data, error } = await supabase.storage
      .from("cupidchat-media")
      .createSignedUploadUrl(storagePath);

    if (error || !data) {
      return errorResponse("UPLOAD_URL_FAILED", "Could not create signed upload URL.", 500);
    }

    return jsonResponse({
      storagePath,
      signedUrl: data.signedUrl,
      token: data.token,
    });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to prepare media upload.", 500);
  }
});
