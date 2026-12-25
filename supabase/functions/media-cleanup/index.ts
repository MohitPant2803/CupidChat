import { loadEnv } from "../_shared/env.ts";
import { errorResponse, handlePreflight, jsonResponse } from "../_shared/http.ts";
import { createAdminClient } from "../_shared/supabase.ts";

// Optional scheduled cleanup endpoint (only deletes rows with expires_at <= now()).
// When CupidChat uses its default permanent retention (expires_at IS NULL),
// this function is a safe no-op and never deletes stored photos or videos.
Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const env = loadEnv();
    const auth = req.headers.get("authorization") ?? "";
    const cronSecret = Deno.env.get("CLEANUP_CRON_SECRET")?.trim();
    if (!cronSecret || auth !== `Bearer ${cronSecret}`) {
      return errorResponse("UNAUTHORIZED", "Valid cleanup bearer secret required.", 401);
    }

    const supabase = createAdminClient(env);
    const nowIso = new Date().toISOString();

    const { data: expired, error } = await supabase
      .from("media_files")
      .select("id, storage_path, deletion_attempts")
      .not("expires_at", "is", null)
      .lte("expires_at", nowIso)
      .in("deletion_status", ["active", "failed"])
      .limit(50);

    if (error) {
      return errorResponse("QUERY_FAILED", "Failed to query expired media.", 500);
    }

    let deletedCount = 0;
    let failedCount = 0;

    for (const row of expired ?? []) {
      const { error: rmErr } = await supabase.storage
        .from("cupidchat-media")
        .remove([row.storage_path]);

      if (rmErr) {
        failedCount++;
        await supabase
          .from("media_files")
          .update({
            deletion_status: "failed",
            deletion_attempts: (row.deletion_attempts ?? 0) + 1,
            last_error: rmErr.message,
          })
          .eq("id", row.id);
      } else {
        deletedCount++;
        await supabase
          .from("media_files")
          .update({
            deletion_status: "deleted",
            deleted_at: new Date().toISOString(),
            last_error: null,
          })
          .eq("id", row.id);
      }
    }

    return jsonResponse({ scanned: (expired ?? []).length, deletedCount, failedCount });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Media cleanup failed.", 500);
  }
});
