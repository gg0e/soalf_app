import { onCall } from "firebase-functions/v2/https";
import { defineSecret } from "firebase-functions/params";
import { getAuth } from "firebase-admin/auth";
import { getStorage } from "firebase-admin/storage";
import { getMessaging } from "firebase-admin/messaging";
import { callableOpts, db, fail, requireUser, str } from "./util";

const TURN_KEY_ID = defineSecret("CLOUDFLARE_TURN_KEY_ID");
const TURN_API_TOKEN = defineSecret("CLOUDFLARE_TURN_API_TOKEN");

/**
 * In-app account deletion (App Store guideline 5.1.1(v)): removes the profile,
 * wallet, friendships, queue entry, uploaded media and the auth account.
 * Reports about this user are kept for safety, as the privacy policy states.
 */
export const deleteAccount = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req, { allowIncomplete: true });
  const friends = await db.collection(`friends/${uid}/list`).get();
  for (const f of friends.docs) await db.doc(`friends/${f.id}/list/${uid}`).delete();
  const chats = await db.collection("chats").where("members", "array-contains", uid).get();
  for (const c of chats.docs) {
    await c.ref.update({ status: "ended", deletedMember: uid });
    await getStorage().bucket().deleteFiles({ prefix: `chat/${c.id}/`, force: true }).catch(() => undefined);
  }
  await db.recursiveDelete(db.doc(`private/${uid}`));
  await db.recursiveDelete(db.doc(`friends/${uid}`));
  await Promise.all([
    db.doc(`profiles/${uid}`).delete(),
    db.doc(`queue/${uid}`).delete(),
    db.doc(`matchSignals/${uid}`).delete(),
  ]);
  await getAuth().deleteUser(uid);
  return { ok: true };
});

/** Voice calls are for friends only. Returns short-lived TURN credentials so calls connect on any network. */
export const startCall = onCall({ ...callableOpts, secrets: [TURN_KEY_ID, TURN_API_TOKEN] }, async (req) => {
  const uid = await requireUser(req);
  const peer = str(req.data?.uid, "الصديق", 128);
  if (!(await db.doc(`friends/${uid}/list/${peer}`).get()).exists) fail("permission-denied", "المكالمات للأصدقاء فقط");
  const callRef = db.collection("calls").doc();
  await callRef.set({ caller: uid, callee: peer, members: [uid, peer], status: "ringing", at: new Date() });
  const tokens = (await db.doc(`private/${peer}`).get()).data()?.fcmTokens as string[] | undefined;
  const caller = (await db.doc(`profiles/${uid}`).get()).data()?.displayName ?? "صديق";
  if (tokens?.length) {
    await getMessaging().sendEachForMulticast({
      tokens, notification: { title: "مكالمة واردة 📞", body: caller }, data: { callId: callRef.id },
      apns: { payload: { aps: { sound: "default", "interruption-level": "time-sensitive" } } },
    }).catch(() => undefined);
  }
  const r = await fetch(`https://rtc.live.cloudflare.com/v1/turn/keys/${TURN_KEY_ID.value()}/credentials/generate`, {
    method: "POST",
    headers: { Authorization: `Bearer ${TURN_API_TOKEN.value()}`, "Content-Type": "application/json" },
    body: JSON.stringify({ ttl: 3600 }),
  });
  const ice = r.ok ? (await r.json()).iceServers : { urls: ["stun:stun.cloudflare.com:3478"] };
  return { callId: callRef.id, iceServers: ice };
});

export const getIceServers = onCall({ ...callableOpts, secrets: [TURN_KEY_ID, TURN_API_TOKEN] }, async (req) => {
  const uid = await requireUser(req);
  const callId = str(req.data?.callId, "المكالمة");
  const call = await db.doc(`calls/${callId}`).get();
  if (!call.exists || !(call.data()!.members as string[]).includes(uid)) fail("not-found", "المكالمة غير موجودة");
  const r = await fetch(`https://rtc.live.cloudflare.com/v1/turn/keys/${TURN_KEY_ID.value()}/credentials/generate`, {
    method: "POST",
    headers: { Authorization: `Bearer ${TURN_API_TOKEN.value()}`, "Content-Type": "application/json" },
    body: JSON.stringify({ ttl: 3600 }),
  });
  return { iceServers: r.ok ? (await r.json()).iceServers : { urls: ["stun:stun.cloudflare.com:3478"] } };
});
