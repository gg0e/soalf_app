import { connect } from "node:http2";
import { createPrivateKey, sign } from "node:crypto";
import { defineSecret } from "firebase-functions/params";
import { logger } from "firebase-functions/v2";
import { BUNDLE_ID } from "./config";
import { db, FieldValue } from "./util";

/**
 * VoIP pushes (PushKit) wake the app so CallKit can ring even when it is closed.
 * FCM cannot send VoIP pushes, so they go straight to Apple's APNs with a token-based key.
 */
export const APNS_KEY_ID = defineSecret("APNS_KEY_ID");
export const APNS_TEAM_ID = defineSecret("APNS_TEAM_ID");
export const APNS_AUTH_KEY = defineSecret("APNS_AUTH_KEY"); // contents of the .p8 file

let cached: { jwt: string; at: number } | null = null;
function providerToken(): string {
  if (cached && Date.now() - cached.at < 40 * 60_000) return cached.jwt;
  const b64 = (o: object) => Buffer.from(JSON.stringify(o)).toString("base64url");
  const head = b64({ alg: "ES256", kid: APNS_KEY_ID.value() });
  const body = b64({ iss: APNS_TEAM_ID.value(), iat: Math.floor(Date.now() / 1000) });
  const key = createPrivateKey(APNS_AUTH_KEY.value().replace(/\\n/g, "\n"));
  const sig = sign("sha256", Buffer.from(`${head}.${body}`), { key, dsaEncoding: "ieee-p1363" }).toString("base64url");
  cached = { jwt: `${head}.${body}.${sig}`, at: Date.now() };
  return cached.jwt;
}

function post(host: string, token: string, payload: object): Promise<{ status: number; reason?: string }> {
  return new Promise((resolve) => {
    const client = connect(`https://${host}`);
    client.on("error", (e) => { logger.warn("apns connection", { error: String(e) }); resolve({ status: 0 }); });
    const req = client.request({
      ":method": "POST", ":path": `/3/device/${token}`,
      authorization: `bearer ${providerToken()}`,
      "apns-topic": `${BUNDLE_ID}.voip`, "apns-push-type": "voip", "apns-priority": "10", "apns-expiration": "0",
      "content-type": "application/json",
    });
    let status = 0; let data = "";
    req.on("response", (h) => { status = Number(h[":status"]); });
    req.on("data", (c) => { data += c; });
    req.on("end", () => {
      client.close();
      let reason: string | undefined;
      try { reason = data ? JSON.parse(data).reason : undefined; } catch { /* ignore */ }
      resolve({ status, reason });
    });
    req.setTimeout(8_000, () => { req.close(); client.close(); resolve({ status: 0, reason: "timeout" }); });
    req.end(JSON.stringify(payload));
  });
}

/** Rings the callee's phone through CallKit. Returns false when they have no VoIP token. */
export async function sendVoipCall(uid: string, payload: { callId: string; callerName: string; caller: string }): Promise<boolean> {
  const priv = (await db.doc(`private/${uid}`).get()).data();
  const voip = priv?.voip as { token: string; sandbox: boolean } | undefined;
  if (!voip?.token) return false;
  if (!APNS_AUTH_KEY.value().includes("PRIVATE KEY")) return false; // APNs key not set up yet: fall back to FCM
  const host = voip.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com";
  const r = await post(host, voip.token, payload);
  if (r.status === 410 || r.reason === "BadDeviceToken" || r.reason === "Unregistered") {
    await db.doc(`private/${uid}`).update({ voip: FieldValue.delete() });
    return false;
  }
  if (r.status !== 200) logger.warn("voip push failed", { status: r.status, reason: r.reason });
  return r.status === 200;
}
