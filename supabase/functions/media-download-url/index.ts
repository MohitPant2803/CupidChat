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

interface DownloadUrlBody {
  mediaId?: string;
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

    const body = await parseJsonBody<DownloadUrlBody>(req);
    if (!body || !isNonEmptyString(body.mediaId, 64)) {
      return errorResponse("INVALID_REQUEST", "mediaId is required.", 400);
    }

    const { data: media, error: fetchErr } = await supabase
      .from("media_files")
      .select("id, private_space_id, storage_path, expires_at, deletion_status")
      .eq("id", body.mediaId)
      .eq("private_space_id", device.privateSpaceId)
      .maybeSingle();

    if (fetchErr || !media) {
      return errorResponse("MEDIA_NOT_FOUND", "Media item not found.", 404);
    }

    if (media.deletion_status !== "active") {
      return errorResponse("MEDIA_EXPIRED", "This media item is no longer available.", 410);
    }

    if (media.expires_at && new Date(media.expires_at).getTime() <= Date.now()) {
      return errorResponse("MEDIA_EXPIRED", "This media item has expired.", 410);
    }

    const { data, error } = await supabase.storage
      .from("cupidchat-media")
      .createSignedUrl(media.storage_path, env.signedUrlTtlSeconds);

    if (error || !data) {
      return errorResponse("DOWNLOAD_URL_FAILED", "Could not generate signed media URL.", 500);
    }

    return jsonResponse({
      signedUrl: data.signedUrl,
      expiresInSeconds: env.signedUrlTtlSeconds,
      mediaExpiresAt: media.expires_at,
    });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to access media.", 500);
  }
});
