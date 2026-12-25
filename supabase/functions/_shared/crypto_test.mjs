import assert from "node:assert/strict";
import crypto from "node:crypto";
import {
  base64UrlDecode,
  deriveInviteVerifier,
  deriveRecoveryLookupId,
  deriveRecoveryVerifier,
  generateChallengeNonce,
  generateInvitationCode,
  generateRecoveryCode,
  mintDeviceJwt,
  parseInvitationCode,
  parseRecoveryCode,
  verifyDeviceSignature,
  verifyRecoveryCode,
} from "./crypto.ts";

// 1. Invitation code format & separation from recovery codes
const inv = generateInvitationCode();
assert.ok(parseInvitationCode(inv), "generated invite must parse");
assert.equal(parseRecoveryCode(inv), null, "invite must never parse as recovery");
assert.ok(
  parseInvitationCode(inv.toLowerCase().replaceAll("-", " ")),
  "case/spacing insensitive",
);

// 2. Recovery code format & separation from invitation codes
const rec = generateRecoveryCode();
const parsedRec = parseRecoveryCode(rec);
assert.ok(parsedRec, "generated recovery must parse");
assert.equal(parseInvitationCode(rec), null, "recovery must never parse as invite");
assert.equal(parsedRec.lookupPrefix.length, 8);
assert.equal(parsedRec.fullNormalized.length, 32);

// 3. Keyed verifiers (PBKDF2-SHA256 210k iterations)
const pepper = crypto.randomBytes(32).toString("hex");
const inviteVerifier = await deriveInviteVerifier(inv, pepper);
assert.equal(inviteVerifier.length, 64);

const { lookupId, verifier } = await deriveRecoveryVerifier(rec, pepper);
assert.equal(lookupId, await deriveRecoveryLookupId(parsedRec.lookupPrefix, pepper));
assert.ok(verifier.startsWith("pbkdf2-sha256$210000$"));
assert.equal(await verifyRecoveryCode(rec, verifier, pepper), true);
assert.equal(
  await verifyRecoveryCode(rec.toLowerCase().replaceAll("-", " "), verifier, pepper),
  true,
);
assert.equal(await verifyRecoveryCode(generateRecoveryCode(), verifier, pepper), false);
assert.equal(await verifyRecoveryCode(rec, verifier, "wrong-pepper"), false);

// 4. ECDSA P-256 signature verification (DER + IEEE P1363 raw)
const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
const spkiB64 = publicKey.export({ type: "spki", format: "der" }).toString("base64");
const nonce = generateChallengeNonce();
const msg = `cupidchat:device_auth:v1:dev-123:${nonce}`;
const derSig = crypto
  .sign("sha256", Buffer.from(msg), { key: privateKey, dsaEncoding: "der" })
  .toString("base64");
const rawSig = crypto
  .sign("sha256", Buffer.from(msg), { key: privateKey, dsaEncoding: "ieee-p1363" })
  .toString("base64");
assert.equal(await verifyDeviceSignature(spkiB64, msg, derSig), true);
assert.equal(await verifyDeviceSignature(spkiB64, msg, rawSig), true);
assert.equal(await verifyDeviceSignature(spkiB64, `${msg}!`, derSig), false);

// 5. ES256 custom JWT minting & verification against public key
const kid = crypto.randomUUID();
const privJwk = { ...privateKey.export({ format: "jwk" }), kid, alg: "ES256" };
const jwt = await mintDeviceJwt(
  {
    deviceId: "11111111-1111-1111-1111-111111111111",
    privateSpaceId: "22222222-2222-2222-2222-222222222222",
    participantSlot: "owner",
    authEpoch: 1,
    issuer: "https://example.supabase.co/auth/v1",
    ttlSeconds: 1800,
  },
  { privateJwk: privJwk, kid },
);
const [h, p, s] = jwt.token.split(".");
const headerObj = JSON.parse(Buffer.from(base64UrlDecode(h)).toString("utf8"));
const payloadObj = JSON.parse(Buffer.from(base64UrlDecode(p)).toString("utf8"));
assert.equal(headerObj.alg, "ES256");
assert.equal(headerObj.kid, kid);
assert.equal(payloadObj.role, "authenticated");
assert.equal(payloadObj.participant_slot, "owner");
assert.equal(payloadObj.auth_epoch, 1);
assert.equal(
  crypto.verify(
    "sha256",
    Buffer.from(`${h}.${p}`),
    { key: publicKey, dsaEncoding: "ieee-p1363" },
    Buffer.from(base64UrlDecode(s)),
  ),
  true,
);

console.log("ALL_CRYPTO_TESTS_PASSED");
