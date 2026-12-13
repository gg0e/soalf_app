import { onCall } from "firebase-functions/v2/https";
import { onObjectFinalized } from "firebase-functions/v2/storage";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { logger } from "firebase-functions/v2";
import { getStorage } from "firebase-admin/storage";
import { getMessaging } from "firebase-admin/messaging";
import { ImageAnnotatorClient } from "@google-cloud/vision";
import { callableOpts, db, fail, FieldValue, requireUser, str, Timestamp } from "./util";
import { BOT_UID, PUSH_THROTTLE_MS, SECRET_MEDIA_URL_TTL_MS, UPLOADS_PER_HOUR } from "./config";
import { botReply } from "./bot";
import { textViolation } from "./textFilter";

/**
 * One-time ("secret") media: Storage rules deny reading it directly. The receiver asks
 * this function once; it records the view and returns a link that expires in seconds.
 */
export const openSecretMedia = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const chatId = str(req.data?.chatId, "المحادثة");
  const messageId = str(req.data?.messageId, "الرسالة");
  const chat = await db.doc(`chats/${chatId}`).get();
  if (!chat.exists || !(chat.data()!.members as string[]).includes(uid)) fail("not-found", "المحادثة غير موجودة");
  const msgRef = db.doc(`chats/${chatId}/messages/${messageId}`);

  const m = (await msgRef.get()).data();
  if (!m?.media?.secret) fail("not-found", "الملف غير موجود");
  if (m.from === uid) fail("permission-denied", "ما تگدر تفتح رسالتك السرية");
  if (m.viewedAt) fail("failed-precondition", "انشافت مسبقاً");
  if (m.deleted) fail("not-found", "انحذفت الرسالة");
  if (m.flagged) fail("failed-precondition", "انحذف الملف لمخالفته الشروط");
  if (!m.moderated) fail("failed-precondition", "الصورة بعدها تنفحص، جرّب بعد ثواني");

  // Sign first, then mark viewed: a network failure never burns the view.
  const [url] = await getStorage().bucket().file(m.media.path).getSignedUrl({
    action: "read", expires: Date.now() + SECRET_MEDIA_URL_TTL_MS,
  });
  const ok = await db.runTransaction(async (tx) => {
    const fresh = (await tx.get(msgRef)).data();
    if (fresh?.viewedAt) return false;
    tx.update(msgRef, { viewedAt: FieldValue.serverTimestamp() });
    return true;
  });
  if (!ok) fail("failed-precondition", "انشافت مسبقاً");
  return { url };
});

const vision = new ImageAnnotatorClient();
const BAD = new Set(["LIKELY", "VERY_LIKELY"]);

/**
 * Applies the moderation verdict once both the uploaded file's check and its message exist.
 * Called from both triggers, so whichever finishes second settles it. Media stays unreadable
 * (Storage rules require moderated == true) until this runs.
 */
async function settle(chatId: string, messageId: string): Promise<void> {
  const msgRef = db.doc(`chats/${chatId}/messages/${messageId}`);
  const checkRef = db.doc(`mediaChecks/${chatId}_${messageId}`);
  const report = await db.runTransaction(async (tx) => {
    const [msg, check] = await Promise.all([tx.get(msgRef), tx.get(checkRef)]);
    const m = msg.data(); const c = check.data();
    if (!m || !c || c.settled || m.moderated || m.flagged) return null;
    tx.update(checkRef, { settled: true });
    if (c.safe && m.media?.path === c.path) { tx.update(msgRef, { moderated: true }); return null; }
    tx.update(msgRef, { flagged: true, media: FieldValue.delete() });
    return c.reason === "content" ? (m.from as string) : null;
  });
  if (report) {
    await db.collection("reports").add({
      reported: report, reporter: "system", chatId, reason: "nudity", status: "open", trusted: true,
      note: "auto: safe search", at: FieldValue.serverTimestamp(),
    });
  }
}

/**
 * Every upload is checked: images for nudity/violence (Cloud Vision), every file against the
 * per-user hourly upload limit. Retries on Vision errors, so nothing is ever approved unchecked.
 */
export const moderateUpload = onObjectFinalized({ region: "europe-west1", retry: true }, async (event) => {
  const { name, contentType, bucket, metadata } = event.data;
  if (!name?.startsWith("chat/")) return;
  const [, chatId, messageId] = name.split("/");
  const file = getStorage().bucket(bucket).file(name);
  const uploader = metadata?.uploader ?? "unknown";

  const hour = Math.floor(Date.now() / 3_600_000);
  const usageRef = db.doc(`usage/${uploader}_${hour}`);
  await usageRef.set({ uploads: FieldValue.increment(1), expireAt: Timestamp.fromMillis((hour + 2) * 3_600_000) }, { merge: true });
  const uploads = ((await usageRef.get()).data()?.uploads as number) ?? 0;

  let safe = true;
  let reason = "";
  if (uploads > UPLOADS_PER_HOUR) {
    safe = false; reason = "rate";
  } else if (contentType?.startsWith("image/")) {
    try {
      const [result] = await vision.safeSearchDetection(`gs://${bucket}/${name}`);
      const s = result.safeSearchAnnotation;
      if (!s) throw new Error("no safe search result");
      if (BAD.has(String(s.adult)) || BAD.has(String(s.violence)) || BAD.has(String(s.racy))) { safe = false; reason = "content"; }
    } catch (e) {
      // Retry for up to an hour; after that fail closed (the photo is never shown unchecked).
      if (Date.now() - Date.parse(event.time) < 3_600_000) throw e;
      logger.error("moderation gave up", { name, error: String(e) });
      safe = false; reason = "error";
    }
  }
  if (!safe) await file.delete({ ignoreNotFound: true });
  await db.doc(`mediaChecks/${chatId}_${messageId}`).set({
    safe, reason, path: name, chatId, uploader, settled: false, at: FieldValue.serverTimestamp(),
  });
  await settle(chatId, messageId);
});

/** Keeps chat previews, counters and unread badges in sync, notifies the other member, and lets the demo bot answer. */
/** What a reply shows of the message it quotes. */
export function quoteOf(o: FirebaseFirestore.DocumentData): string {
  if (o.deleted) return "رسالة محذوفة";
  if (o.flagged) return "رسالة مخفية";
  if (o.type === "voice") return "رسالة صوتية";
  if (o.type === "image") return o.media?.secret ? "صورة سرية" : "صورة";
  return String(o.text ?? "").slice(0, 120);
}

async function verifyReply(ref: FirebaseFirestore.DocumentReference, chatId: string, r: { id?: unknown; from?: unknown; preview?: unknown }) {
  const id = String(r.id ?? "");
  const orig = /^[A-Za-z0-9]{1,40}$/.test(id) ? (await db.doc(`chats/${chatId}/messages/${id}`).get()).data() : undefined;
  if (!orig) { await ref.update({ replyTo: FieldValue.delete() }); return; }
  const fixed = { id, from: orig.from, preview: quoteOf(orig) };
  if (fixed.from !== r.from || fixed.preview !== r.preview) await ref.update({ replyTo: fixed });
}

export const onMessageCreated = onDocumentCreated({ document: "chats/{chatId}/messages/{messageId}", region: "europe-west1" }, async (event) => {
  const m = event.data?.data();
  if (!m) return;
  const { chatId, messageId } = event.params;
  if (m.media) await settle(chatId, messageId);
  // The quote is rebuilt from the original message, so nobody can put words in the other person's mouth.
  if (m.replyTo) await verifyReply(event.data!.ref, chatId, m.replyTo);
  // Text filter: sexual words, phone numbers, links and handles are hidden for the receiver.
  const violation = m.from === BOT_UID ? null : m.type === "text" ? textViolation(String(m.text ?? "")) : null;
  if (violation) await event.data!.ref.update({ flagged: true, flagReason: violation });

  const chatRef = db.doc(`chats/${chatId}`);
  const chat = (await chatRef.get()).data();
  if (!chat) return;
  const peer = (chat.members as string[]).find((x) => x !== m.from)!;
  const preview = violation ? "رسالة محذوفة" : m.type === "text" ? String(m.text).slice(0, 80)
    : m.type === "voice" ? "رسالة صوتية" : m.media?.secret ? "صورة سرية" : "صورة";
  const lastPush = (chat.lastPushAt?.[peer] as Timestamp | undefined)?.toMillis() ?? 0;
  const push = peer !== BOT_UID && Date.now() - lastPush > PUSH_THROTTLE_MS;
  await chatRef.update({
    lastMessage: { id: messageId, from: m.from, preview, type: m.type },
    lastMessageAt: FieldValue.serverTimestamp(),
    msgCount: FieldValue.increment(1),
    [`counts.${m.from}`]: FieldValue.increment(1),
    hiddenFor: [],
    [`unread.${peer}`]: FieldValue.increment(1),
    ...(push ? { [`lastPushAt.${peer}`]: FieldValue.serverTimestamp() } : {}),
  });

  if (peer === BOT_UID) {
    if (chat.status === "active") await botReply(chatId, ((chat.msgCount as number) ?? 0) + 1);
    return;
  }
  if (!push) return;
  const tokens = (await db.doc(`private/${peer}`).get()).data()?.fcmTokens as string[] | undefined;
  if (!tokens?.length) return;
  const sender = (await db.doc(`profiles/${m.from}`).get()).data()?.displayName ?? "سوالف";
  const res = await getMessaging().sendEachForMulticast({
    tokens,
    notification: { title: sender, body: chat.kind === "random" ? "رسالة جديدة" : preview },
    data: { chatId },
    apns: { payload: { aps: { sound: "default", "thread-id": chatId } } },
  });
  const dead = res.responses.map((r, i) => (!r.success ? tokens[i] : null)).filter(Boolean);
  if (dead.length) await db.doc(`private/${peer}`).update({ fcmTokens: FieldValue.arrayRemove(...dead) });
});

export const registerPushToken = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req, { allowIncomplete: true });
  const token = str(req.data?.token, "token", 4096);
  // A device belongs to one account at a time: detach it from any other account first.
  const others = await db.collection("private").where("fcmTokens", "array-contains", token).limit(10).get();
  await Promise.all(others.docs.filter((d) => d.id !== uid).map((d) => d.ref.update({ fcmTokens: FieldValue.arrayRemove(token) })));
  const ref = db.doc(`private/${uid}`);
  const tokens = ((await ref.get()).data()?.fcmTokens as string[] | undefined) ?? [];
  // Keep the 5 most recent devices.
  const next = [...tokens.filter((t) => t !== token), token].slice(-5);
  await ref.set({ fcmTokens: next }, { merge: true });
  return { ok: true };
});

/**
 * Delete for everyone: the sender removes a message from the chat for both sides (within 24h).
 * A copy is kept server-side for 30 days only, so reports about it can still be reviewed.
 */
export const deleteMessage = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const chatId = str(req.data?.chatId, "المحادثة");
  const messageId = str(req.data?.messageId, "الرسالة", 40);
  const chatRef = db.doc(`chats/${chatId}`);
  const msgRef = db.doc(`chats/${chatId}/messages/${messageId}`);
  const [chat, msg] = await Promise.all([chatRef.get(), msgRef.get()]);
  if (!chat.exists || !(chat.data()!.members as string[]).includes(uid)) fail("not-found", "المحادثة غير موجودة");
  const m = msg.data();
  if (!m || m.deleted) fail("not-found", "الرسالة غير موجودة");
  if (m.from !== uid) fail("permission-denied", "تگدر تحذف رسائلك بس");
  if (Date.now() - ((m.at as Timestamp | undefined)?.toMillis() ?? 0) > 86_400_000) fail("failed-precondition", "تگدر تحذف الرسالة خلال ٢٤ ساعة بس");

  await db.doc(`deletedMessages/${chatId}_${messageId}`).set({
    ...m, chatId, messageId, deletedAt: FieldValue.serverTimestamp(), expireAt: Timestamp.fromMillis(Date.now() + 30 * 86_400_000),
  });
  await msgRef.update({
    deleted: true, text: FieldValue.delete(), media: FieldValue.delete(), replyTo: FieldValue.delete(),
  });
  if (m.media?.path) await getStorage().bucket().file(m.media.path).delete({ ignoreNotFound: true });
  // Quotes of this message in later replies must not keep its text.
  const replies = await msgRef.parent.where("replyTo.id", "==", messageId).limit(200).get();
  if (!replies.empty) {
    const b = db.batch();
    replies.docs.forEach((d) => b.update(d.ref, { "replyTo.preview": "رسالة محذوفة" }));
    await b.commit();
  }
  // A deleted message no longer counts towards unlocking photos and voice notes.
  await chatRef.update({
    [`counts.${uid}`]: FieldValue.increment(-1),
    ...(chat.data()!.lastMessage?.id === messageId ? { "lastMessage.preview": "انحذفت رسالة" } : {}),
  });
  return { ok: true };
});

/** Detaches this device from the account before sign-out, so the next user gets no old notifications. */
export const unregisterPushToken = onCall(callableOpts, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) return { ok: true };
  const token = str(req.data?.token, "token", 4096);
  await db.doc(`private/${uid}`).update({ fcmTokens: FieldValue.arrayRemove(token) }).catch(() => undefined);
  if (typeof req.data?.voip === "string") {
    const priv = (await db.doc(`private/${uid}`).get()).data();
    if (priv?.voip?.token === req.data.voip) await db.doc(`private/${uid}`).update({ voip: FieldValue.delete() });
  }
  return { ok: true };
});

/** Stores this phone's PushKit token so calls can ring through CallKit. */
export const registerVoipToken = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req, { allowIncomplete: true });
  const token = str(req.data?.token, "token", 200);
  if (!/^[0-9a-f]{64,200}$/.test(token)) fail("invalid-argument", "token غير صالح");
  const others = await db.collection("private").where("voip.token", "==", token).limit(10).get();
  await Promise.all(others.docs.filter((d) => d.id !== uid).map((d) => d.ref.update({ voip: FieldValue.delete() })));
  await db.doc(`private/${uid}`).set({ voip: { token, sandbox: req.data?.sandbox === true } }, { merge: true });
  return { ok: true };
});

/** Deletes uploads whose message was never sent (abandoned or abusive uploads). */
export const sweepOrphanMedia = onSchedule({ schedule: "every 60 minutes", region: "europe-west1" }, async () => {
  const old = await db.collection("mediaChecks").where("settled", "==", false)
    .where("at", "<", Timestamp.fromMillis(Date.now() - 3_600_000)).limit(300).get();
  for (const d of old.docs) {
    const c = d.data();
    const [, chatId, messageId] = String(c.path).split("/");
    if ((await db.doc(`chats/${chatId}/messages/${messageId}`).get()).exists) { await settle(chatId, messageId); continue; }
    await getStorage().bucket().file(c.path).delete({ ignoreNotFound: true });
    await d.ref.delete();
  }
});

export const markRead = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const chatId = str(req.data?.chatId, "المحادثة");
  const ref = db.doc(`chats/${chatId}`);
  const chat = await ref.get();
  if (!chat.exists || !(chat.data()!.members as string[]).includes(uid)) fail("not-found", "المحادثة غير موجودة");
  await ref.update({ [`unread.${uid}`]: 0, [`readAt.${uid}`]: FieldValue.serverTimestamp() });
  return { ok: true };
});
