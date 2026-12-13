import { onCall } from "firebase-functions/v2/https";
import { onObjectFinalized } from "firebase-functions/v2/storage";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { logger } from "firebase-functions/v2";
import { getStorage } from "firebase-admin/storage";
import { getMessaging } from "firebase-admin/messaging";
import { ImageAnnotatorClient } from "@google-cloud/vision";
import { callableOpts, db, fail, FieldValue, requireUser, str } from "./util";
import { SECRET_MEDIA_URL_TTL_MS } from "./config";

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

  const path = await db.runTransaction(async (tx) => {
    const m = (await tx.get(msgRef)).data();
    if (!m?.media?.secret) fail("not-found", "الملف غير موجود");
    if (m.from === uid) fail("permission-denied", "ما تگدر تفتح رسالتك السرية");
    if (m.viewedAt) fail("failed-precondition", "انشافت مسبقاً");
    if (m.flagged) fail("failed-precondition", "انحذف الملف لمخالفته الشروط");
    tx.update(msgRef, { viewedAt: FieldValue.serverTimestamp() });
    return m.media.path as string;
  });

  const [url] = await getStorage().bucket().file(path).getSignedUrl({
    action: "read", expires: Date.now() + SECRET_MEDIA_URL_TTL_MS,
  });
  return { url };
});

const vision = new ImageAnnotatorClient();
const BAD = new Set(["LIKELY", "VERY_LIKELY"]);

/** Every image sent in chat is checked for nudity/violence; violations are deleted and flagged. */
export const moderateUpload = onObjectFinalized({ region: "europe-west1" }, async (event) => {
  const { name, contentType, bucket } = event.data;
  if (!name?.startsWith("chat/") || !contentType?.startsWith("image/")) return;
  const [, chatId, messageId] = name.split("/");
  try {
    const [result] = await vision.safeSearchDetection(`gs://${bucket}/${name}`);
    const s = result.safeSearchAnnotation;
    if (!s || !(BAD.has(String(s.adult)) || BAD.has(String(s.violence)) || BAD.has(String(s.racy)))) return;
    await getStorage().bucket(bucket).file(name).delete({ ignoreNotFound: true });
    const msgRef = db.doc(`chats/${chatId}/messages/${messageId}`);
    const msg = (await msgRef.get()).data();
    await msgRef.set({ flagged: true, media: FieldValue.delete() }, { merge: true });
    if (msg?.from) {
      await db.collection("reports").add({
        reported: msg.from, reporter: "system", chatId, reason: "nudity", status: "open",
        note: "auto: safe search", at: FieldValue.serverTimestamp(),
      });
    }
  } catch (e) {
    logger.error("moderation failed", { name, error: String(e) });
  }
});

/** Keeps chat previews and unread counters in sync, and notifies the other member. */
export const onMessageCreated = onDocumentCreated({ document: "chats/{chatId}/messages/{messageId}", region: "europe-west1" }, async (event) => {
  const m = event.data?.data();
  if (!m) return;
  const chatRef = db.doc(`chats/${event.params.chatId}`);
  const chat = (await chatRef.get()).data();
  if (!chat) return;
  const peer = (chat.members as string[]).find((x) => x !== m.from)!;
  const preview = m.type === "text" ? String(m.text).slice(0, 80)
    : m.type === "voice" ? "رسالة صوتية" : m.media?.secret ? "رسالة سرية" : m.type === "video" ? "فيديو" : "صورة";
  await chatRef.update({
    lastMessage: { from: m.from, preview, type: m.type },
    lastMessageAt: FieldValue.serverTimestamp(),
    [`unread.${peer}`]: FieldValue.increment(1),
  });

  const tokens = (await db.doc(`private/${peer}`).get()).data()?.fcmTokens as string[] | undefined;
  if (!tokens?.length) return;
  const sender = (await db.doc(`profiles/${m.from}`).get()).data()?.displayName ?? "سوالف";
  const res = await getMessaging().sendEachForMulticast({
    tokens,
    notification: { title: sender, body: chat.kind === "random" ? "رسالة جديدة" : preview },
    data: { chatId: event.params.chatId },
    apns: { payload: { aps: { sound: "default", "thread-id": event.params.chatId } } },
  });
  const dead = res.responses.map((r, i) => (!r.success ? tokens[i] : null)).filter(Boolean);
  if (dead.length) await db.doc(`private/${peer}`).update({ fcmTokens: FieldValue.arrayRemove(...dead) });
});

export const registerPushToken = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req, { allowIncomplete: true });
  const token = str(req.data?.token, "token", 4096);
  await db.doc(`private/${uid}`).set({ fcmTokens: FieldValue.arrayUnion(token) }, { merge: true });
  return { ok: true };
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
