import { createClient, SupabaseClient } from "npm:@supabase/supabase-js@2";
import type { CupidEnv } from "./env.ts";
import { corsHeaders, errorResponse } from "./http.ts";
import { sha256Hex } from "./crypto.ts";

export function createAdminClient(env: CupidEnv): SupabaseClient {
  return createClient(env.supabaseUrl, env.secretKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export async function enforceRateLimit(
  supabase: SupabaseClient,
  bucketRaw: string,
  maxAttempts: number,
  windowSeconds: number,
  lockSeconds: number,
): Promise<Response | null> {
  // Hash bucket keys (e.g. client IPs) so raw IPs are not stored unnecessarily.
  const bucketKey = await sha256Hex(bucketRaw);
  const { data, error } = await supabase.rpc("consume_rate_limit", {
    p_bucket_key: bucketKey,
    p_max_attempts: maxAttempts,
    p_window_seconds: windowSeconds,
    p_lock_seconds: lockSeconds,
  });

  if (error || !data || data.length === 0) {
    return errorResponse("RATE_LIMIT_UNAVAILABLE", "Unable to verify request rate.", 503);
  }

  const row = data[0];
  if (!row.allowed) {
    return new Response(
      JSON.stringify({
        error: {
          code: "RATE_LIMITED",
          message: `Too many attempts. Try again in ${row.retry_after_seconds}s.`,
          retry_after_seconds: row.retry_after_seconds,
        },
      }),
      {
        status: 429,
        headers: {
          ...corsHeaders,
          "Content-Type": "application/json",
          "Retry-After": String(row.retry_after_seconds),
          "Cache-Control": "no-store",
        },
      },
    );
  }
  return null;
}

/**
 * Extract the device_id from a verified Supabase Bearer JWT header.
 * NOTE: For sensitive endpoints we ALSO require a fresh ECDSA challenge signature
 * AND verify the live authorized_devices row in Postgres.
 */
export function extractBearerToken(req: Request): string | null {
  const auth = req.headers.get("authorization");
  if (!auth || !auth.toLowerCase().startsWith("bearer ")) return null;
  return auth.slice(7).trim();
}
