import { onCall } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { auth as authV1 } from "firebase-functions/v1";
import { callableOpts, db, fail, FieldValue, moveGems, oneOf, requireUser, str, Timestamp } from "./util";
import { cleanName, validateName } from "./names";
import { MIN_AGE, NAME_COOLDOWN_DAYS, ONLINE_WINDOW_MS, WELCOME_GEMS } from "./config";
import { COUNTRIES } from "./countries";
import { carriedRestriction } from "./identity";

export const GENDERS = ["male", "female"] as const;

function ageOn(birth: Date, now = new Date()): number {
  let age = now.getUTCFullYear() - birth.getUTCFullYear();
  const m = now.getUTCMonth() - birth.getUTCMonth();
  if (m < 0 || (m === 0 && now.getUTCDate() < birth.getUTCDate())) age--;
  return age;
}

/** Creates the private wallet doc the moment an auth account exists. */
export const onUserCreated = authV1.user().onCreate(async (user) => {
  // create() never overwrites: a retried trigger cannot reset a wallet or a finished profile.
  await db.doc(`private/${user.uid}`).create({ gems: 0, onboarded: false, createdAt: FieldValue.serverTimestamp() })
    .catch((e) => { if (e?.code !== 6) throw e; }); // 6 = ALREADY_EXISTS
});

/** First-run profile. Age is verified here (18+) and can never be changed by the client. */
export const completeOnboarding = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req, { allowIncomplete: true });
  const d = req.data ?? {};
  const name = cleanName(str(d.displayName, "الاسم", 40));
  const nameError = validateName(name);
  if (nameError) fail("invalid-argument", nameError);
  const gender = oneOf(d.gender, GENDERS, "الجنس");
  const country = oneOf(d.country, COUNTRIES, "الدولة");
  const birth = new Date(str(d.birthDate, "تاريخ الميلاد", 10) + "T00:00:00Z");
  if (Number.isNaN(birth.getTime())) fail("invalid-argument", "تاريخ الميلاد غير صالح");
  const age = ageOn(birth);
  if (age < MIN_AGE) fail("failed-precondition", "لازم يكون عمرك 18 سنة أو أكثر");
  if (age > 100) fail("invalid-argument", "تاريخ الميلاد غير صالح");
  const restricted = await carriedRestriction(uid);
  if (restricted) {
    await db.doc(`private/${uid}`).set(
      restricted.forever ? { bannedForever: true } : { suspendedUntil: restricted.until }, { merge: true });
    fail("permission-denied", restricted.forever ? "حسابك محظور" : "حسابك موقوف مؤقتاً");
  }

  await db.runTransaction(async (tx) => {
    const privRef = db.doc(`private/${uid}`);
    const priv = await tx.get(privRef);
    if (priv.data()?.onboarded) fail("already-exists", "الحساب مكتمل مسبقاً");
    // Reads first, then writes: moveGems reads inside the same transaction.
    await moveGems(tx, uid, WELCOME_GEMS, "welcome", "welcome");
    tx.set(privRef, {
      ...(priv.exists ? {} : { createdAt: FieldValue.serverTimestamp() }),
      onboarded: true,
      birthDate: Timestamp.fromDate(birth),
      nameChangedAt: FieldValue.serverTimestamp(),
      plusUntil: null,
    }, { merge: true });
    tx.set(db.doc(`profiles/${uid}`), {
      displayName: name, gender, country, age, avatar: Math.floor(Math.random() * 8),
      plus: false, createdAt: FieldValue.serverTimestamp(), lastSeen: FieldValue.serverTimestamp(),
    });
  });
  return { ok: true };
});

/** Name, country and avatar changes. Gender and birth date are locked after onboarding. */
export const updateProfile = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const d = req.data ?? {};
  const profileUpdate: Record<string, unknown> = {};
  const privUpdate: Record<string, unknown> = {};

  if (d.displayName !== undefined) {
    const name = cleanName(str(d.displayName, "الاسم", 40));
    const err = validateName(name);
    if (err) fail("invalid-argument", err);
    const priv = (await db.doc(`private/${uid}`).get()).data();
    const last = (priv?.nameChangedAt as Timestamp | undefined)?.toMillis() ?? 0;
    const wait = last + NAME_COOLDOWN_DAYS * 86_400_000 - Date.now();
    if (wait > 0) fail("resource-exhausted", `تگدر تغيّر اسمك بعد ${Math.ceil(wait / 86_400_000)} يوم`);
    profileUpdate.displayName = name;
    privUpdate.nameChangedAt = FieldValue.serverTimestamp();
  }
  if (d.country !== undefined) profileUpdate.country = oneOf(d.country, COUNTRIES, "الدولة");
  if (d.avatar !== undefined) {
    if (!Number.isInteger(d.avatar) || d.avatar < 0 || d.avatar > 7) fail("invalid-argument", "الصورة غير صالحة");
    profileUpdate.avatar = d.avatar;
  }
  if (!Object.keys(profileUpdate).length) fail("invalid-argument", "ماكو تغيير");
  const batch = db.batch();
  batch.update(db.doc(`profiles/${uid}`), profileUpdate);
  if (Object.keys(privUpdate).length) batch.set(db.doc(`private/${uid}`), privUpdate, { merge: true });
  await batch.commit();
  return { ok: true };
});

/** Presence ping (every 4 minutes while the app is open); keeps "online now" honest without letting clients write profiles. */
export const heartbeat = onCall(callableOpts, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) fail("unauthenticated", "سجّل دخولك أولاً");
  await db.doc(`profiles/${uid}`).update({ lastSeen: FieldValue.serverTimestamp() }).catch(() => undefined);
  return { ok: true };
});

/** Publishes the "online now" number so clients never need to list profiles. */
export const updateOnlineCount = onSchedule({ schedule: "every 2 minutes", region: "europe-west1" }, async () => {
  const since = Timestamp.fromMillis(Date.now() - ONLINE_WINDOW_MS);
  const count = (await db.collection("profiles").where("lastSeen", ">", since).count().get()).data().count;
  await db.doc("stats/online").set({ count, at: FieldValue.serverTimestamp() });
});
