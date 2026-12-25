// Environment loader for CupidChat Edge Functions.
// Supports modern Supabase 2026 keys (sb_secret_ / ES256 JWK) with safe
// fallback for legacy SUPABASE_SERVICE_ROLE_KEY / HS256 projects.

export interface CupidEnv {
  supabaseUrl: string;
  secretKey: string;
  invitePepper: string;
  recoveryPepper: string;
  customJwtPrivateJwk: JsonWebKey | null;
  customJwtKid: string | null;
  customJwtIssuer: string;
  legacyJwtSecret: string | null;
  invitationExpiryHours: number;
  jointRecoveryExpiryMinutes: number;
  jwtTtlSeconds: number;
  photoVideoExpiryHours: number;
  voiceNoteRetentionDays: number;
  signedUrlTtlSeconds: number;
}

function requiredEnv(name: string, fallback?: string): string {
  const val = Deno.env.get(name) ?? (fallback ? Deno.env.get(fallback) : undefined);
  if (!val || val.trim().length === 0) {
    throw new Error(`Missing required server environment variable: ${name}`);
  }
  return val.trim();
}

export function loadEnv(): CupidEnv {
  const supabaseUrl = requiredEnv("SUPABASE_URL");
  const secretKey = requiredEnv("CUPID_SECRET_KEY", "SUPABASE_SERVICE_ROLE_KEY");
  const invitePepper = requiredEnv("INVITE_CODE_PEPPER");
  const recoveryPepper = requiredEnv("RECOVERY_CODE_PEPPER");

  const rawJwk = Deno.env.get("CUSTOM_JWT_PRIVATE_JWK")?.trim();
  const customJwtPrivateJwk = rawJwk ? (JSON.parse(rawJwk) as JsonWebKey) : null;
  const customJwtKid = Deno.env.get("CUSTOM_JWT_KID")?.trim() || null;
  const customJwtIssuer =
    Deno.env.get("CUSTOM_JWT_ISSUER")?.trim() || `${supabaseUrl}/auth/v1`;
  const legacyJwtSecret = Deno.env.get("LEGACY_JWT_SECRET")?.trim() || null;

  if (!customJwtPrivateJwk && !legacyJwtSecret) {
    throw new Error(
      "JWT signing not configured: set CUSTOM_JWT_PRIVATE_JWK (ES256) or LEGACY_JWT_SECRET (HS256).",
    );
  }

  return {
    supabaseUrl,
    secretKey,
    invitePepper,
    recoveryPepper,
    customJwtPrivateJwk,
    customJwtKid,
    customJwtIssuer,
    legacyJwtSecret,
    invitationExpiryHours: Number(Deno.env.get("INVITATION_EXPIRY_HOURS") ?? "24"),
    jointRecoveryExpiryMinutes: Number(
      Deno.env.get("JOINT_RECOVERY_EXPIRY_MINUTES") ?? "30",
    ),
    jwtTtlSeconds: Number(Deno.env.get("DEVICE_JWT_TTL_SECONDS") ?? "1800"),
    // 0 = permanent storage (CupidChat default; no auto-deletion).
    photoVideoExpiryHours: Number(Deno.env.get("PHOTO_VIDEO_EXPIRY_HOURS") ?? "0"),
    voiceNoteRetentionDays: Number(Deno.env.get("VOICE_NOTE_RETENTION_DAYS") ?? "0"),
    signedUrlTtlSeconds: Math.min(
      300,
      Math.max(30, Number(Deno.env.get("SIGNED_URL_TTL_SECONDS") ?? "120")),
    ),
  };
}
