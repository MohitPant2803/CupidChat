import { loadEnv } from "../_shared/env.ts";
import { authenticateActiveDevice } from "../_shared/auth.ts";
import { base64UrlEncode } from "../_shared/crypto.ts";
import {
  errorResponse,
  handlePreflight,
  jsonResponse,
} from "../_shared/http.ts";
import { createAdminClient, enforceRateLimit } from "../_shared/supabase.ts";

const encoder = new TextEncoder();

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const clean = pem
    .replace(/\\n/g, "\n")
    .replace(/-----BEGIN PRIVATE KEY-----/, "")
    .replace(/-----END PRIVATE KEY-----/, "")
    .replace(/\s+/g, "");
  const binary = atob(clean);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

async function getGoogleAccessToken(
  clientEmail: string,
  privateKeyPem: string,
): Promise<string> {
  const nowSec = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(encoder.encode(JSON.stringify({ alg: "RS256", typ: "JWT" })));
  const claim = base64UrlEncode(
    encoder.encode(
      JSON.stringify({
        iss: clientEmail,
        scope: "https://www.googleapis.com/auth/firebase.messaging",
        aud: "https://oauth2.googleapis.com/token",
        iat: nowSec,
        exp: nowSec + 3600,
      }),
    ),
  );
  const signingInput = `${header}.${claim}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToArrayBuffer(privateKeyPem),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    encoder.encode(signingInput),
  );
  const assertion = `${signingInput}.${base64UrlEncode(new Uint8Array(sig))}`;

  const tokenRes = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  if (!tokenRes.ok) {
    throw new Error("FCM_OAUTH_FAILED");
  }
  const tokenJson = (await tokenRes.json()) as { access_token: string };
  return tokenJson.access_token;
}

// Privacy-preserving FCM HTTP v1 push trigger.
// NEVER includes message plaintext, captions, or media details in push payloads.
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

    const limited = await enforceRateLimit(supabase, `push:${device.deviceId}`, 60, 60, 60);
    if (limited) return limited;

    const projectId = Deno.env.get("FCM_PROJECT_ID")?.trim();
    const clientEmail = Deno.env.get("FCM_CLIENT_EMAIL")?.trim();
    const privateKey = Deno.env.get("FCM_PRIVATE_KEY")?.trim();
    if (
      !projectId ||
      !clientEmail ||
      !privateKey ||
      projectId.startsWith("PENDING_") ||
      projectId.includes("YOUR_FIREBASE")
    ) {
      // Graceful no-op when FCM is not configured yet on a fork/dev project.
      return jsonResponse({ sent: false, reason: "FCM_NOT_CONFIGURED" });
    }

    const { data: peer } = await supabase
      .from("authorized_devices")
      .select("id")
      .eq("private_space_id", device.privateSpaceId)
      .eq("device_status", "active")
      .is("revoked_at", null)
      .neq("id", device.deviceId)
      .maybeSingle();

    if (!peer) {
      return jsonResponse({ sent: false, reason: "NO_ACTIVE_PEER" });
    }

    const { data: prefs } = await supabase
      .from("user_preferences")
      .select("notification_settings")
      .eq("device_id", peer.id)
      .maybeSingle();

    const notifPrefs = (prefs?.notification_settings ?? {}) as Record<string, unknown>;
    if (notifPrefs.pushEnabled === false) {
      return jsonResponse({ sent: false, reason: "PEER_MUTED" });
    }

    const { data: tokenRow } = await supabase
      .from("device_tokens")
      .select("token")
      .eq("device_id", peer.id)
      .maybeSingle();

    if (!tokenRow?.token) {
      return jsonResponse({ sent: false, reason: "NO_DEVICE_TOKEN" });
    }

    const accessToken = await getGoogleAccessToken(clientEmail, privateKey);
    const fcmRes = await fetch(
      `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${accessToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          message: {
            token: tokenRow.token,
            // Privacy-safe minimal notification — zero message content leaked.
            notification: {
              title: "CupidChat",
              body: "New message",
            },
            data: {
              event: "new_message",
            },
            android: {
              priority: "high",
              notification: {
                sound: notifPrefs.soundEnabled === false ? undefined : "default",
                channel_id: "cupidchat_messages",
              },
            },
          },
        }),
      },
    );

    if (!fcmRes.ok) {
      return jsonResponse({ sent: false, reason: "FCM_DELIVERY_FAILED" });
    }

    return jsonResponse({ sent: true });
  } catch {
    return errorResponse("INTERNAL_ERROR", "Unable to send push notification.", 500);
  }
});
