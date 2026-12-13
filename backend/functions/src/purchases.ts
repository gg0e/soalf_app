import { createHash } from "node:crypto";
import { readFileSync, readdirSync, existsSync } from "node:fs";
import { join } from "node:path";
import { onCall, onRequest } from "firebase-functions/v2/https";
import { logger } from "firebase-functions/v2";
import {
  Environment, JWSTransactionDecodedPayload, NotificationTypeV2, SignedDataVerifier,
} from "@apple/app-store-server-library";
import { BUNDLE_ID, GEM_PRODUCTS, PLUS_PRODUCTS, SANDBOX_GEM_CAP } from "./config";
import { callableOpts, db, fail, FieldValue, moveGems, requireUser, Timestamp } from "./util";
import { isPlus } from "./match";

/**
 * Security model for purchases:
 * 1. The app sends only Apple's signed transaction (JWS). Nothing the client claims is trusted.
 * 2. The JWS signature is verified against Apple's root certificates, bundle id and environment.
 * 3. appAccountToken must equal this user's token, so a transaction cannot be replayed by another account.
 * 4. Each transactionId is claimed exactly once (transactions/{id}), so it cannot be redeemed twice.
 * 5. Gems are written only by the server, in a transaction with a ledger entry. Firestore rules forbid client writes.
 * 6. Refunds and revocations arrive through App Store Server Notifications V2 and are clawed back.
 */

const APP_APPLE_ID = Number(process.env.APP_APPLE_ID ?? "0") || undefined;
const CERT_DIR = join(__dirname, "..", "certs");

let verifiers: SignedDataVerifier[] | null = null;
function getVerifiers(): SignedDataVerifier[] {
  if (verifiers) return verifiers;
  if (!existsSync(CERT_DIR)) throw new Error("Apple root certificates missing: run scripts/fetch-apple-certs.sh");
  const roots = readdirSync(CERT_DIR).filter((f) => f.endsWith(".cer")).map((f) => readFileSync(join(CERT_DIR, f)));
  // Production first; App Review and TestFlight purchases are sandbox, so they are accepted too.
  // The production verifier needs the app's Apple ID (App Store Connect > App Information).
  if (!APP_APPLE_ID) logger.error("APP_APPLE_ID is not set: production purchases cannot be verified");
  verifiers = [
    ...(APP_APPLE_ID ? [new SignedDataVerifier(roots, true, Environment.PRODUCTION, BUNDLE_ID, APP_APPLE_ID)] : []),
    new SignedDataVerifier(roots, true, Environment.SANDBOX, BUNDLE_ID),
  ];
  return verifiers;
}

async function decodeTransaction(jws: string): Promise<JWSTransactionDecodedPayload> {
  let lastError: unknown;
  for (const v of getVerifiers()) {
    try { return await v.verifyAndDecodeTransaction(jws); } catch (e) { lastError = e; }
  }
  logger.warn("transaction verification failed", { error: String(lastError) });
  fail("permission-denied", "عملية الشراء غير صالحة");
}

/** Deterministic per-user UUID that the app passes to StoreKit as appAccountToken. */
export function accountToken(uid: string): string {
  const h = createHash("sha256").update(`soalef:${uid}`).digest("hex");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-a${h.slice(17, 20)}-${h.slice(20, 32)}`;
}

export const getPurchaseToken = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const token = accountToken(uid);
  // Lets server notifications find the buyer even if the app never reported the purchase.
  await db.doc(`purchaseTokens/${token}`).set({ uid });
  return { token };
});

async function applyTransaction(uid: string, t: JWSTransactionDecodedPayload) {
  const id = t.transactionId!;
  const productId = t.productId!;
  const claimRef = db.doc(`transactions/${id}`);

  await db.runTransaction(async (tx) => {
    const claim = await tx.get(claimRef);
    if (claim.exists && claim.data()!.uid !== uid) fail("permission-denied", "عملية الشراء تابعة لحساب ثاني");
    if (claim.exists) return; // already applied: idempotent

    if (GEM_PRODUCTS[productId]) {
      const qty = Math.max(1, t.quantity ?? 1);
      let grant = GEM_PRODUCTS[productId] * qty;
      const sandbox = t.environment === Environment.SANDBOX;
      const privRef = db.doc(`private/${uid}`);
      const used = sandbox ? (((await tx.get(privRef)).data()?.sandboxGems as number) ?? 0) : 0;
      // Sandbox purchases are free (TestFlight / App Review): capped per account.
      if (sandbox) grant = Math.max(0, Math.min(grant, SANDBOX_GEM_CAP - used));
      if (grant > 0) await moveGems(tx, uid, grant, `purchase:${productId}`, `tx_${id}`);
      if (sandbox && grant > 0) tx.set(privRef, { sandboxGems: used + grant }, { merge: true });
    } else if (PLUS_PRODUCTS[productId]) {
      const expires = t.expiresDate ? Timestamp.fromMillis(t.expiresDate) : null;
      if (!expires || expires.toMillis() < Date.now()) fail("failed-precondition", "الاشتراك منتهي");
      tx.set(db.doc(`private/${uid}`), {
        plusUntil: expires, plusProduct: productId, plusOriginalTx: t.originalTransactionId,
        plusSandbox: t.environment === Environment.SANDBOX,
      }, { merge: true });
      tx.update(db.doc(`profiles/${uid}`), { plus: true });
    } else {
      fail("invalid-argument", "منتج غير معروف");
    }
    tx.set(claimRef, {
      uid, productId, originalTransactionId: t.originalTransactionId ?? null,
      environment: t.environment ?? null, at: FieldValue.serverTimestamp(),
    });
  });
}

/** Called by the app after StoreKit reports a verified purchase. */
export const verifyPurchase = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const jws = req.data?.signedTransaction;
  if (typeof jws !== "string" || jws.length > 20_000) fail("invalid-argument", "بيانات الشراء غير صالحة");
  const t = await decodeTransaction(jws);
  if (t.bundleId !== BUNDLE_ID) fail("permission-denied", "عملية الشراء غير صالحة");
  if (t.appAccountToken?.toLowerCase() !== accountToken(uid)) fail("permission-denied", "عملية الشراء تابعة لحساب ثاني");
  if (t.revocationDate) fail("failed-precondition", "تم استرجاع هذه العملية");
  await applyTransaction(uid, t);
  const priv = (await db.doc(`private/${uid}`).get()).data();
  return { gems: priv?.gems ?? 0, plus: isPlus(priv) };
});

/** Plus members collect their monthly gems once every 30 days while the subscription is active. */
export const claimPlusGems = onCall(callableOpts, async (req) => {
  const uid = await requireUser(req);
  const ref = db.doc(`private/${uid}`);
  return db.runTransaction(async (tx) => {
    const p = (await tx.get(ref)).data();
    if (!isPlus(p)) fail("failed-precondition", "هاي الميزة لمشتركين Plus");
    const last = (p!.plusClaimedAt as Timestamp | undefined)?.toMillis() ?? 0;
    if (Date.now() - last < 30 * 86_400_000) fail("resource-exhausted", "استلمت مجوهرات هذا الشهر");
    const period = Math.floor(Date.now() / (30 * 86_400_000));
    let gems = PLUS_PRODUCTS[p!.plusProduct as string]?.monthlyGems ?? 500;
    // A free sandbox (TestFlight) subscription shares the sandbox gem cap.
    const used = (p!.sandboxGems as number) ?? 0;
    if (p!.plusSandbox) gems = Math.max(0, Math.min(gems, SANDBOX_GEM_CAP - used));
    if (gems <= 0) fail("failed-precondition", "اشتراك تجريبي: وصلت حد المجوهرات التجريبية");
    await moveGems(tx, uid, gems, "plus_monthly", `plus_${period}`);
    tx.set(ref, { plusClaimedAt: FieldValue.serverTimestamp(), ...(p!.plusSandbox ? { sandboxGems: used + gems } : {}) }, { merge: true });
    return { granted: gems };
  });
});

/**
 * App Store Server Notifications V2 endpoint (set this URL in App Store Connect).
 * Handles renewals, expiry, refunds and revocations so nobody keeps what they did not pay for.
 */
export const appStoreNotifications = onRequest({ region: "europe-west1" }, async (req, res) => {
  if (req.method !== "POST" || typeof req.body?.signedPayload !== "string") { res.status(400).end(); return; }
  let decoded;
  for (const v of getVerifiers()) {
    try { decoded = await v.verifyAndDecodeNotification(req.body.signedPayload); break; } catch { /* try next */ }
  }
  if (!decoded?.data?.signedTransactionInfo) { res.status(401).end(); return; }
  const v = getVerifiers()[decoded.data.environment === Environment.SANDBOX ? 1 : 0];
  const t = await v.verifyAndDecodeTransaction(decoded.data.signedTransactionInfo);

  // Find the owner: by original transaction (subscriptions) or by the claimed transaction.
  const claim = await db.doc(`transactions/${t.transactionId}`).get();
  let uid: string | undefined = claim.data()?.uid;
  if (!uid && t.originalTransactionId) {
    const owner = await db.collection("transactions").where("originalTransactionId", "==", t.originalTransactionId).limit(1).get();
    uid = owner.docs[0]?.data().uid;
  }
  if (!uid && t.appAccountToken) {
    uid = (await db.doc(`purchaseTokens/${t.appAccountToken.toLowerCase()}`).get()).data()?.uid;
  }
  if (!uid) { logger.warn("notification for unknown owner", { tx: t.transactionId }); res.status(200).end(); return; }

  const type = decoded.notificationType;
  if (type === NotificationTypeV2.REFUND || type === NotificationTypeV2.REVOKE) {
    if (t.productId && GEM_PRODUCTS[t.productId]) {
      // Take back exactly what was granted, even if it was spent: the balance may go negative,
      // which blocks paid features until it is paid off.
      const granted = (await db.doc(`private/${uid}/ledger/tx_${t.transactionId}`).get()).data()?.delta as number | undefined;
      if (granted && granted > 0) {
        await db.runTransaction(async (tx) => {
          await moveGems(tx, uid!, -granted, "refund", `refund_${t.transactionId}`, true);
        });
      }
    } else {
      await setPlus(uid, null, t);
    }
  } else if (type === NotificationTypeV2.DID_RENEW || type === NotificationTypeV2.SUBSCRIBED) {
    if (t.expiresDate) await setPlus(uid, Timestamp.fromMillis(t.expiresDate), t);
    await db.doc(`transactions/${t.transactionId}`).set(
      { uid, productId: t.productId, originalTransactionId: t.originalTransactionId ?? null, at: FieldValue.serverTimestamp() },
      { merge: true },
    );
  } else if (type === NotificationTypeV2.EXPIRED || type === NotificationTypeV2.GRACE_PERIOD_EXPIRED) {
    await setPlus(uid, null, t);
  }
  res.status(200).end();
});

/**
 * Applies a subscription change from a server notification. Notifications can arrive late or
 * out of order, so an expiry or refund only removes Plus if it concerns the period we hold, and
 * a renewal only ever extends it. Deleted accounts are ignored (and acknowledged).
 */
async function setPlus(uid: string, until: Timestamp | null, t: JWSTransactionDecodedPayload) {
  const privRef = db.doc(`private/${uid}`);
  await db.runTransaction(async (tx) => {
    const [priv, profile] = await Promise.all([tx.get(privRef), tx.get(db.doc(`profiles/${uid}`))]);
    if (!priv.exists) return;
    const current = (priv.data()!.plusUntil as Timestamp | null | undefined)?.toMillis() ?? 0;
    let next: Timestamp | null;
    if (until) {
      if (until.toMillis() <= current) return; // older renewal: keep the later expiry
      next = until;
    } else {
      const ends = t.expiresDate ?? Date.now();
      if (current > ends + 60_000) return; // a newer period is active
      next = null;
    }
    tx.set(privRef, {
      plusUntil: next,
      ...(until && t.productId ? { plusProduct: t.productId, plusSandbox: t.environment === Environment.SANDBOX } : {}),
    }, { merge: true });
    if (profile.exists) tx.update(profile.ref, { plus: !!next && next.toMillis() > Date.now() });
  });
}
