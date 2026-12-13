import { onCall } from "firebase-functions/v2/https";
import { callableOpts, chatIdFor, db, fail, FieldValue, oneOf, requireUser, str, Timestamp } from "./util";
import { AUTO_SUSPEND_REPORTS } from "./config";

const REPORT_REASONS = ["harassment", "threat", "minor", "nudity", "spam", "fake", "hate", "other"] as const;

async function sharedChat(uid: string, chatId: string): Promise<{ peer: string; data: FirebaseFirestore.DocumentData }> {
  const snap = await db.doc(`chats/${chatId}`).get();
  const members = (snap.data()?.members as string[] | undefined) ?? [];
  if (!snap.exists || !members.includes(uid)) fail("not-found", "المحادثة غير موجودة");
  return { peer: members.find((m) => m !== uid)!, data: snap.data()! };
}

/** Friend requests can only be sent to someone you have actually chatted with. */
export const sendFriendRequest = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const { peer } = await sharedChat(uid, str(req.data?.chatId, "المحادثة"));
  if ((await db.doc(`private/${peer}/blocks/${uid}`).get()).exists) fail("permission-denied", "ما تگدر ترسل طلب");
  if ((await db.doc(`friends/${uid}/list/${peer}`).get()).exists) fail("already-exists", "انتو أصدقاء أصلاً");
  const reverse = await db.doc(`friendRequests/${peer}_${uid}`).get();
  if (reverse.exists) return accept(uid, peer);
  await db.doc(`friendRequests/${uid}_${peer}`).set({ from: uid, to: peer, at: FieldValue.serverTimestamp() });
  return { status: "sent" };
});

async function accept(uid: string, peer: string) {
  const chatId = chatIdFor(uid, peer);
  const batch = db.batch();
  batch.delete(db.doc(`friendRequests/${peer}_${uid}`));
  batch.delete(db.doc(`friendRequests/${uid}_${peer}`));
  batch.set(db.doc(`friends/${uid}/list/${peer}`), { since: FieldValue.serverTimestamp(), chatId });
  batch.set(db.doc(`friends/${peer}/list/${uid}`), { since: FieldValue.serverTimestamp(), chatId });
  batch.set(db.doc(`chats/${chatId}`), {
    members: [uid, peer], kind: "friend", status: "active",
    startedAt: FieldValue.serverTimestamp(), lastMessageAt: FieldValue.serverTimestamp(),
    lastMessage: null, unread: { [uid]: 0, [peer]: 0 },
  }, { merge: true });
  await batch.commit();
  return { status: "friends", chatId };
}

export const respondFriendRequest = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const from = str(req.data?.from, "الطلب", 128);
  const ref = db.doc(`friendRequests/${from}_${uid}`);
  if (!(await ref.get()).exists) fail("not-found", "الطلب غير موجود");
  if (req.data?.accept === true) return accept(uid, from);
  await ref.delete();
  return { status: "declined" };
});

export const removeFriend = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const peer = str(req.data?.uid, "الصديق", 128);
  const chatId = chatIdFor(uid, peer);
  const batch = db.batch();
  batch.delete(db.doc(`friends/${uid}/list/${peer}`));
  batch.delete(db.doc(`friends/${peer}/list/${uid}`));
  batch.set(db.doc(`chats/${chatId}`), { status: "ended" }, { merge: true });
  await batch.commit();
  return { ok: true };
});

/** Block: ends every shared chat, removes the friendship and stops future matches. */
export const blockUser = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const { peer } = await sharedChat(uid, str(req.data?.chatId, "المحادثة"));
  await blockPair(uid, peer);
  return { ok: true };
});

async function blockPair(uid: string, peer: string) {
  const shared = await db.collection("chats").where("members", "array-contains", uid).get();
  const batch = db.batch();
  batch.set(db.doc(`private/${uid}/blocks/${peer}`), { at: FieldValue.serverTimestamp() });
  batch.delete(db.doc(`friends/${uid}/list/${peer}`));
  batch.delete(db.doc(`friends/${peer}/list/${uid}`));
  shared.docs.filter((d) => (d.data().members as string[]).includes(peer))
    .forEach((d) => batch.update(d.ref, { status: "ended", endedBy: uid, endedAt: FieldValue.serverTimestamp() }));
  await batch.commit();
}

/**
 * Report (+ block). Reports go to a moderation queue; enough distinct reporters
 * in 24h suspend the account automatically until a moderator reviews it.
 */
export const reportUser = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const chatId = str(req.data?.chatId, "المحادثة");
  const reason = oneOf(req.data?.reason, REPORT_REASONS, "السبب");
  const note = typeof req.data?.note === "string" ? req.data.note.slice(0, 500) : "";
  const { peer } = await sharedChat(uid, chatId);

  // Evidence for moderators: the last messages of the reported user in this chat.
  const recent = await db.collection(`chats/${chatId}/messages`).orderBy("at", "desc").limit(30).get();
  const evidence = recent.docs.filter((d) => d.data().from === peer).map((d) => ({ id: d.id, ...d.data() }));

  await db.doc(`reports/${peer}_${uid}_${chatId}`).set({
    reported: peer, reporter: uid, chatId, reason, note, evidence, status: "open", at: FieldValue.serverTimestamp(),
  });
  await blockPair(uid, peer);

  const since = Timestamp.fromMillis(Date.now() - 86_400_000);
  const count = (await db.collection("reports").where("reported", "==", peer).where("at", ">", since).count().get()).data().count;
  const urgent = reason === "minor" || reason === "threat";
  if (count >= AUTO_SUSPEND_REPORTS || (urgent && count >= 2)) {
    await db.doc(`private/${peer}`).set({ suspendedUntil: Timestamp.fromMillis(Date.now() + 86_400_000) }, { merge: true });
  }
  return { ok: true };
});
