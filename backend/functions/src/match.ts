import { onCall } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { callableOpts, chatIdFor, db, fail, FieldValue, GemOp, moveGemsMany, oneOf, requireUser, Timestamp } from "./util";
import { BOT_AFTER_MS, BOT_UID, demoBotEnabled, FILTER_MATCH_COST, PLUS_FREE_FILTERS, QUEUE_TTL_MS } from "./config";
import { COUNTRIES } from "./countries";
import { ensureBotProfile, botGreeting } from "./bot";

const GENDER_FILTERS = ["any", "male", "female"] as const;
const RECENT_PAIR_MS = 10 * 60_000;

interface QueueEntry {
  uid: string;
  gender: string;
  country: string;
  wantGender: string;
  wantCountry: string;
  paid: boolean;
  at: Timestamp;     // refreshed on every poll: stale entries are not matched
  since: Timestamp;  // when this search started
}

function accepts(seeker: QueueEntry, other: QueueEntry): boolean {
  if (seeker.wantGender !== "any" && other.gender !== seeker.wantGender) return false;
  if (seeker.wantCountry !== "any" && other.country !== seeker.wantCountry) return false;
  return true;
}

async function excludedPair(a: string, b: string): Promise<boolean> {
  const [x, y, r] = await Promise.all([
    db.doc(`private/${a}/blocks/${b}`).get(),
    db.doc(`private/${b}/blocks/${a}`).get(),
    db.doc(`private/${a}/recent/${b}`).get(),
  ]);
  if (x.exists || y.exists) return true;
  return r.exists && (r.data()!.at as Timestamp).toMillis() > Date.now() - RECENT_PAIR_MS;
}

function newChat(tx: FirebaseFirestore.Transaction, id: string, a: string, b: string) {
  tx.set(db.doc(`chats/${id}`), {
    members: [a, b], kind: "random", status: "active", msgCount: 0,
    startedAt: FieldValue.serverTimestamp(), lastMessageAt: FieldValue.serverTimestamp(),
    lastMessage: null, unread: { [a]: 0, [b]: 0 },
  });
}

/**
 * Joins the random-match queue, or pairs with a compatible waiting user.
 * The app calls this every few seconds while searching, so two people who start at the
 * same moment still find each other and the queue only holds people who are really there.
 * Filters cost gems, charged only when a match is actually made.
 */
export const findMatch = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const wantGender = oneOf(req.data?.gender ?? "any", GENDER_FILTERS, "الفلتر");
  const wantCountry = req.data?.country === undefined || req.data.country === "any"
    ? "any" : oneOf(req.data.country, COUNTRIES, "الدولة");

  const [profileSnap, privSnap, queued] = await Promise.all([
    db.doc(`profiles/${uid}`).get(), db.doc(`private/${uid}`).get(), db.doc(`queue/${uid}`).get(),
  ]);
  const me = profileSnap.data();
  if (!me) fail("failed-precondition", "أكمل ملفك الشخصي أولاً");
  const plus = isPlus(privSnap.data());
  const filtered = wantGender !== "any" || wantCountry !== "any";
  const paid = filtered && !(plus && PLUS_FREE_FILTERS);
  if (paid && ((privSnap.data()?.gems as number) ?? 0) < FILTER_MATCH_COST) {
    fail("resource-exhausted", "رصيد المجوهرات ما يكفي للفلتر");
  }

  const now = Timestamp.now();
  const prev = queued.data() as QueueEntry | undefined;
  const sameSearch = prev && prev.wantGender === wantGender && prev.wantCountry === wantCountry
    && prev.at.toMillis() > Date.now() - QUEUE_TTL_MS;
  const mine: QueueEntry = {
    uid, gender: me.gender, country: me.country, wantGender, wantCountry, paid, at: now,
    since: sameSearch ? prev!.since : now,
  };

  // Candidates: oldest first, fresh only. Compatibility is checked both ways.
  const fresh = Timestamp.fromMillis(Date.now() - QUEUE_TTL_MS);
  const waiting = await db.collection("queue").where("at", ">", fresh).orderBy("at").limit(50).get();
  for (const doc of waiting.docs) {
    const other = doc.data() as QueueEntry;
    if (other.uid === uid) continue;
    if (!accepts(mine, other) || !accepts(other, mine)) continue;
    if (await excludedPair(uid, other.uid)) continue;

    const chatId = await db.runTransaction(async (tx) => {
      const otherRef = db.doc(`queue/${other.uid}`);
      const [otherQ, otherWallet] = await Promise.all([tx.get(otherRef), tx.get(db.doc(`private/${other.uid}`))]);
      if (!otherQ.exists) return null; // taken by someone else meanwhile
      // The waiting user ran out of gems since queueing: drop them, not this caller.
      if (other.paid && ((otherWallet.data()?.gems as number) ?? 0) < FILTER_MATCH_COST) {
        tx.delete(otherRef);
        tx.set(db.doc(`matchSignals/${other.uid}`), { chatId: null, searching: false, reason: "gems", at: FieldValue.serverTimestamp() });
        return null;
      }
      const id = `${chatIdFor(uid, other.uid)}_${Date.now()}`;
      const ops: GemOp[] = [];
      if (mine.paid) ops.push({ uid, delta: -FILTER_MATCH_COST, reason: "match_filter", ref: `match_${id}_${uid}` });
      if (other.paid) ops.push({ uid: other.uid, delta: -FILTER_MATCH_COST, reason: "match_filter", ref: `match_${id}_${other.uid}` });
      await moveGemsMany(tx, ops);
      tx.delete(otherRef);
      tx.delete(db.doc(`queue/${uid}`));
      newChat(tx, id, uid, other.uid);
      for (const [a, b] of [[uid, other.uid], [other.uid, uid]]) {
        tx.set(db.doc(`private/${a}/recent/${b}`), { at: FieldValue.serverTimestamp() });
        tx.set(db.doc(`matchSignals/${a}`), { chatId: id, peer: b, at: FieldValue.serverTimestamp() });
      }
      return id;
    });
    if (chatId) return { status: "matched", chatId };
  }

  // Nobody around: after a short wait, offer the clearly-labelled demo partner (unfiltered searches only).
  if (demoBotEnabled() && !filtered && Date.now() - mine.since.toMillis() >= BOT_AFTER_MS
      && !(await db.doc(`private/${uid}/blocks/${BOT_UID}`).get()).exists) {
    await ensureBotProfile();
    const id = `${chatIdFor(uid, BOT_UID)}_${Date.now()}`;
    await db.runTransaction(async (tx) => {
      tx.delete(db.doc(`queue/${uid}`));
      newChat(tx, id, uid, BOT_UID);
      tx.set(db.doc(`matchSignals/${uid}`), { chatId: id, peer: BOT_UID, at: FieldValue.serverTimestamp() });
    });
    await botGreeting(id);
    return { status: "matched", chatId: id };
  }

  await db.doc(`queue/${uid}`).set(mine);
  if (!sameSearch) {
    await db.doc(`matchSignals/${uid}`).set({ chatId: null, searching: true, at: FieldValue.serverTimestamp() });
  }
  return { status: "waiting" };
});

export const cancelMatch = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req, { allowIncomplete: true });
  await db.doc(`queue/${uid}`).delete();
  await db.doc(`matchSignals/${uid}`).set({ chatId: null, searching: false, at: FieldValue.serverTimestamp() });
  return { ok: true };
});

/** Ends a chat for both sides ("skip"). Messages stay readable, sending is closed. */
export const endChat = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const chatId = String(req.data?.chatId ?? "");
  if (!chatId || chatId.length > 200) fail("invalid-argument", "المحادثة غير صالحة");
  const ref = db.doc(`chats/${chatId}`);
  const snap = await ref.get();
  if (!snap.exists || !(snap.data()!.members as string[]).includes(uid)) fail("not-found", "المحادثة غير موجودة");
  if (snap.data()!.kind === "friend") fail("failed-precondition", "ما تگدر تنهي محادثة صديق");
  await ref.update({ status: "ended", endedBy: uid, endedAt: FieldValue.serverTimestamp() });
  return { ok: true };
});

export function isPlus(priv: FirebaseFirestore.DocumentData | undefined): boolean {
  const until = priv?.plusUntil as Timestamp | null | undefined;
  return !!until && until.toMillis() > Date.now();
}

/** Clears abandoned queue entries every minute (the app stopped polling). */
export const sweepQueue = onSchedule({ schedule: "every 1 minutes", region: "europe-west1" }, async () => {
  const stale = await db.collection("queue").where("at", "<", Timestamp.fromMillis(Date.now() - QUEUE_TTL_MS)).limit(400).get();
  const batch = db.batch();
  stale.docs.forEach((d) => {
    batch.delete(d.ref);
    batch.set(db.doc(`matchSignals/${d.id}`), { chatId: null, searching: false, at: FieldValue.serverTimestamp() });
  });
  if (!stale.empty) await batch.commit();
});
