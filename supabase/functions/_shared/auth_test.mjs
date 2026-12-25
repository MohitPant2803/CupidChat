import assert from "node:assert/strict";
import crypto from "node:crypto";
import { mintDeviceJwt } from "./crypto.ts";
import { verifyDeviceJwtClaims } from "./auth.ts";

const { privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
const { privateKey: otherKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
const kid = crypto.randomUUID();
const privJwk = { ...privateKey.export({ format: "jwk" }), kid, alg: "ES256" };
const otherJwk = { ...otherKey.export({ format: "jwk" }), kid, alg: "ES256" };

// 1. Valid ES256 token passes
const valid = await mintDeviceJwt(
  {
    deviceId: "11111111-1111-1111-1111-111111111111",
    privateSpaceId: "22222222-2222-2222-2222-222222222222",
    participantSlot: "partner",
    authEpoch: 3,
    issuer: "https://example.supabase.co/auth/v1",
    ttlSeconds: 300,
  },
  { privateJwk: privJwk, kid },
);
const claims = await verifyDeviceJwtClaims(valid.token, { privateJwk: privJwk });
assert.ok(claims);
assert.equal(claims.deviceId, "11111111-1111-1111-1111-111111111111");
assert.equal(claims.participantSlot, "partner");
assert.equal(claims.authEpoch, 3);

// 2. Wrong signing key fails
assert.equal(await verifyDeviceJwtClaims(valid.token, { privateJwk: otherJwk }), null);

// 3. Expired token fails
const expired = await mintDeviceJwt(
  {
    deviceId: "11111111-1111-1111-1111-111111111111",
    privateSpaceId: "22222222-2222-2222-2222-222222222222",
    participantSlot: "owner",
    authEpoch: 1,
    issuer: "https://example.supabase.co/auth/v1",
    ttlSeconds: -10,
  },
  { privateJwk: privJwk, kid },
);
assert.equal(await verifyDeviceJwtClaims(expired.token, { privateJwk: privJwk }), null);

// 4. Tampered token fails
const parts = valid.token.split(".");
const tampered = `${parts[0]}.${parts[1].slice(0, -2)}AA.${parts[2]}`;
assert.equal(await verifyDeviceJwtClaims(tampered, { privateJwk: privJwk }), null);

console.log("ALL_AUTH_JWT_TESTS_PASSED");
