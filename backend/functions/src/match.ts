import { onCall } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { callableOpts, chatIdFor, db, fail, FieldValue, GemOp, moveGemsMany, oneOf, requireUser, Timestamp } from "./util";
import { FILTER_MATCH_COST, PLUS_FREE_FILTERS, QUEUE_TTL_MS } from "./config";
import { COUNTRIES } from "./countries";

const GENDER_FILTERS = ["any", "male", "female"] as const;

interface QueueEntry {
  uid: string;
  gender: string;
  country: string;
  wantGender: string;
  wantCountry: string;
  paid: boolean;
  at: Timestamp;
}

function accepts(seeker: QueueEntry, other: QueueEntry): boolean {
  if (seeker.wantGender !== "any" && other.gender !== seeker.wantGender) return false;
  if (seeker.wantCountry !== "any" && other.country !== seeker.wantCountry) return false;
  return true;
}

async function isBlockedPair(a: string, b: string): Promise<boolean> {
  const [x, y] = await Promise.all([
    db.doc(`private/${a}/blocks/${b}`).get(),
    db.doc(`private/${b}/blocks/${a}`).get(),
  ]);
  return x.exists || y.exists;
}

/**
 * Joins the random-match queue, or pairs immediately with a compatible waiting user.
 * Filters cost gems, charged only when a match is actually made (refunded otherwise).
 */
export const findMatch = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const wantGender = oneOf(req.data?.gender ?? "any", GENDER_FILTERS, "الفلتر");
  const wantCountry = req.data?.country === undefined || req.data.country === "any"
    ? "any" : oneOf(req.data.country, COUNTRIES, "الدولة");

  const [profileSnap, privSnap] = await Promise.all([db.doc(`profiles/${uid}`).get(), db.doc(`private/${uid}`).get()]);
  const me = profileSnap.data()!;
  const plus = isPlus(privSnap.data());
  const filtered = wantGender !== "any" || wantCountry !== "any";
  const paid = filtered && !(plus && PLUS_FREE_FILTERS);
  if (paid && ((privSnap.data()?.gems as number) ?? 0) < FILTER_MATCH_COST) {
    fail("resource-exhausted", "رصيد المجوهرات ما يكفي للفلتر");
  }

  const mine: QueueEntry = {
    uid, gender: me.gender, country: me.country, wantGender, wantCountry, paid, at: Timestamp.now(),
  };

  // Candidates: oldest first, fresh only. Compatibility is checked both ways.
  const fresh = Timestamp.fromMillis(Date.now() - QUEUE_TTL_MS);
  const waiting = await db.collection("queue").where("at", ">", fresh).orderBy("at").limit(50).get();
  for (const doc of waiting.docs) {
    const other = doc.data() as QueueEntry;
    if (other.uid === uid) continue;
    if (!accepts(mine, other) || !accepts(other, mine)) continue;
    if (await isBlockedPair(uid, other.uid)) continue;
    const recent = await db.doc(`private/${uid}/recent/${other.uid}`).get();
    if (recent.exists && (recent.data()!.at as Timestamp).toMillis() > Date.now() - 10 * 60_000) continue;

    const chatId = await db.runTransaction(async (tx) => {
      const otherRef = db.doc(`queue/${other.uid}`);
      const fresh = await tx.get(otherRef);
      if (!fresh.exists) return null; // taken by someone else meanwhile
      const id = `${chatIdFor(uid, other.uid)}_${Date.now()}`;
      const ops: GemOp[] = [];
      if (mine.paid) ops.push({ uid, delta: -FILTER_MATCH_COST, reason: "match_filter", ref: `match_${id}_${uid}` });
      if (other.paid) ops.push({ uid: other.uid, delta: -FILTER_MATCH_COST, reason: "match_filter", ref: `match_${id}_${other.uid}` });
      await moveGemsMany(tx, ops);
      tx.delete(otherRef);
      tx.delete(db.doc(`queue/${uid}`));
      tx.set(db.doc(`chats/${id}`), {
        members: [uid, other.uid], kind: "random", status: "active",
        startedAt: FieldValue.serverTimestamp(), lastMessageAt: FieldValue.serverTimestamp(),
        lastMessage: null, unread: { [uid]: 0, [other.uid]: 0 },
      });
      for (const [a, b] of [[uid, other.uid], [other.uid, uid]]) {
        tx.set(db.doc(`private/${a}/recent/${b}`), { at: FieldValue.serverTimestamp() });
        tx.set(db.doc(`matchSignals/${a}`), { chatId: id, peer: b, at: FieldValue.serverTimestamp() });
      }
      return id;
    });
    if (chatId) return { status: "matched", chatId };
  }

  await db.doc(`queue/${uid}`).set(mine);
  await db.doc(`matchSignals/${uid}`).set({ chatId: null, searching: true, at: FieldValue.serverTimestamp() });
  return { status: "waiting" };
});

export const cancelMatch = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  await db.doc(`queue/${uid}`).delete();
  await db.doc(`matchSignals/${uid}`).set({ chatId: null, searching: false, at: FieldValue.serverTimestamp() });
  return { ok: true };
});

/** Ends a chat for both sides ("skip"). Messages stay readable, sending is closed. */
export const endChat = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const chatId = String(req.data?.chatId ?? "");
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

/** Clears abandoned queue entries every minute so stale users are never matched. */
export const sweepQueue = onSchedule({ schedule: "every 1 minutes", region: "europe-west1" }, async () => {
  const stale = await db.collection("queue").where("at", "<", Timestamp.fromMillis(Date.now() - QUEUE_TTL_MS)).limit(400).get();
  const batch = db.batch();
  stale.docs.forEach((d) => {
    batch.delete(d.ref);
    batch.set(db.doc(`matchSignals/${d.id}`), { chatId: null, searching: false, at: FieldValue.serverTimestamp() });
  });
  if (!stale.empty) await batch.commit();
});
