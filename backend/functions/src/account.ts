import { onCall } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { defineSecret } from "firebase-functions/params";
import { getAuth } from "firebase-admin/auth";
import { getStorage } from "firebase-admin/storage";
import { getMessaging } from "firebase-admin/messaging";
import { callableOpts, db, fail, FieldValue, requireUser, str, Timestamp } from "./util";
import { CALL_RING_MS } from "./config";
import { rememberRestriction } from "./identity";
import { accountToken } from "./purchases";
import { APNS_AUTH_KEY, APNS_KEY_ID, APNS_TEAM_ID, sendVoipCall } from "./voip";

const TURN_KEY_ID = defineSecret("CLOUDFLARE_TURN_KEY_ID");
const TURN_API_TOKEN = defineSecret("CLOUDFLARE_TURN_API_TOKEN");

/**
 * In-app account deletion (App Store guideline 5.1.1(v)): removes the profile,
 * wallet, friendships, requests, queue entry, uploaded media and the auth account.
 * Suspended users may delete too. The app revokes the Sign in with Apple token first.
 * Reports about this user and purchase records are kept, as the privacy policy states.
 */
export const deleteAccount = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req, { allowIncomplete: true, allowSuspended: true });
  // A banned or suspended account may delete itself (App Store rule), but the restriction
  // follows its Apple/Google identity, so deleting is not a way around it.
  const priv = (await db.doc(`private/${uid}`).get()).data();
  if (priv?.bannedForever) await rememberRestriction(uid, null);
  else if (priv?.suspendedUntil && (priv.suspendedUntil as Timestamp).toMillis() > Date.now()) {
    await rememberRestriction(uid, priv.suspendedUntil as Timestamp);
  }
  const friends = await db.collection(`friends/${uid}/list`).get();
  for (const f of friends.docs) await db.doc(`friends/${f.id}/list/${uid}`).delete();
  const [sent, received] = await Promise.all([
    db.collection("friendRequests").where("from", "==", uid).get(),
    db.collection("friendRequests").where("to", "==", uid).get(),
  ]);
  await Promise.all([...sent.docs, ...received.docs].map((d) => d.ref.delete()));
  const chats = await db.collection("chats").where("members", "array-contains", uid).get();
  for (const c of chats.docs) {
    await c.ref.update({ status: "ended", deletedMember: uid });
    await getStorage().bucket().deleteFiles({ prefix: `chat/${c.id}/`, force: true }).catch(() => undefined);
  }
  const checks = await Promise.all(chats.docs.map((c) => db.collection("mediaChecks").where("chatId", "==", c.id).get()));
  await Promise.all(checks.flatMap((q) => q.docs.map((d) => d.ref.delete())));
  const calls = await db.collection("calls").where("members", "array-contains", uid).get();
  await Promise.all(calls.docs.map((d) => db.recursiveDelete(d.ref)));
  await db.recursiveDelete(db.doc(`private/${uid}`));
  await db.recursiveDelete(db.doc(`friends/${uid}`));
  await Promise.all([
    db.doc(`profiles/${uid}`).delete(),
    db.doc(`queue/${uid}`).delete(),
    db.doc(`matchSignals/${uid}`).delete(),
    db.doc(`rate/${uid}`).delete(),
    db.doc(`callLocks/${uid}`).delete(),
    db.doc(`purchaseTokens/${accountToken(uid)}`).delete(),
  ]);
  await getAuth().deleteUser(uid);
  return { ok: true };
});

async function iceServers(): Promise<unknown> {
  const r = await fetch(`https://rtc.live.cloudflare.com/v1/turn/keys/${TURN_KEY_ID.value()}/credentials/generate`, {
    method: "POST",
    headers: { Authorization: `Bearer ${TURN_API_TOKEN.value()}`, "Content-Type": "application/json" },
    body: JSON.stringify({ ttl: 3600 }),
  }).catch(() => null);
  return r?.ok ? (await r.json()).iceServers : [{ urls: ["stun:stun.cloudflare.com:3478"] }];
}

/** A call that still holds its members (ringing recently, or connected). */
function isLive(c: FirebaseFirestore.DocumentData | undefined): boolean {
  if (!c) return false;
  const at = (c.at as Timestamp).toMillis();
  if (c.status === "ringing") return at > Date.now() - CALL_RING_MS;
  return c.status === "accepted" && at > Date.now() - 4 * 3_600_000;
}

export const startCall = onCall({ ...callableOpts, secrets: [TURN_KEY_ID, TURN_API_TOKEN, APNS_KEY_ID, APNS_TEAM_ID, APNS_AUTH_KEY] }, async (req) => {
  const uid = await requireUser(req);
  const peer = str(req.data?.uid, "الصديق", 128);
  if (!(await db.doc(`friends/${uid}/list/${peer}`).get()).exists) fail("permission-denied", "المكالمات للأصدقاء فقط");
  const callRef = db.collection("calls").doc();
  // One lock per person, taken in a transaction: two calls at the same moment cannot both ring.
  await db.runTransaction(async (tx) => {
    const locks = await tx.getAll(db.doc(`callLocks/${uid}`), db.doc(`callLocks/${peer}`));
    const held = await Promise.all(locks.map((l) => {
      const id = l.data()?.callId as string | undefined;
      return id ? tx.get(db.doc(`calls/${id}`)) : Promise.resolve(undefined);
    }));
    if (isLive(held[0]?.data())) fail("failed-precondition", "عندك مكالمة شغالة");
    if (isLive(held[1]?.data())) fail("failed-precondition", "صديقك بمكالمة ثانية هسه");
    tx.set(callRef, { caller: uid, callee: peer, members: [uid, peer], status: "ringing", at: Timestamp.now() });
    locks.forEach((l) => tx.set(l.ref, { callId: callRef.id }));
  });
  const caller = (await db.doc(`profiles/${uid}`).get()).data()?.displayName ?? "صديق";
  // Ring through CallKit (works with the app closed); fall back to a normal notification.
  const rang = await sendVoipCall(peer, { callId: callRef.id, callerName: caller, caller: uid }).catch(() => false);
  const tokens = (await db.doc(`private/${peer}`).get()).data()?.fcmTokens as string[] | undefined;
  if (!rang && tokens?.length) {
    await getMessaging().sendEachForMulticast({
      tokens, notification: { title: "مكالمة واردة 📞", body: caller }, data: { callId: callRef.id },
      apns: { payload: { aps: { sound: "default" } } },
    }).catch(() => undefined);
  }
  return { callId: callRef.id, iceServers: await iceServers() };
});

export const getIceServers = onCall({ ...callableOpts, secrets: [TURN_KEY_ID, TURN_API_TOKEN] }, async (req) => {
  const uid = await requireUser(req);
  const callId = str(req.data?.callId, "المكالمة");
  const call = await db.doc(`calls/${callId}`).get();
  if (!call.exists || !(call.data()!.members as string[]).includes(uid)) fail("not-found", "المكالمة غير موجودة");
  return { iceServers: await iceServers() };
});

/** Unanswered calls become "missed"; calls left open by a crashed app are closed. */
export const sweepCalls = onSchedule({ schedule: "every 5 minutes", region: "europe-west1" }, async () => {
  const batch = db.batch();
  const ringing = await db.collection("calls").where("status", "==", "ringing")
    .where("at", "<", Timestamp.fromMillis(Date.now() - CALL_RING_MS)).limit(400).get();
  ringing.docs.forEach((d) => batch.update(d.ref, { status: "missed", endedAt: FieldValue.serverTimestamp() }));
  const stuck = await db.collection("calls").where("status", "==", "accepted")
    .where("at", "<", Timestamp.fromMillis(Date.now() - 4 * 3_600_000)).limit(400).get();
  stuck.docs.forEach((d) => batch.update(d.ref, { status: "ended", endedAt: FieldValue.serverTimestamp() }));
  if (!ringing.empty || !stuck.empty) await batch.commit();
});
