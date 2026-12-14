import { initializeApp, getApps } from "firebase-admin/app";
import { getFirestore, FieldValue, Transaction, Timestamp } from "firebase-admin/firestore";
import { HttpsError, CallableRequest, CallableOptions } from "firebase-functions/v2/https";

if (!getApps().length) initializeApp();
export const db = getFirestore();
export { FieldValue, Timestamp };

/** Options shared by every callable: App Check is mandatory so only the genuine app can call. */
export const callableOpts: CallableOptions = {
  region: "europe-west1",
  // APP_CHECK=off only for test builds installed outside the App Store (they cannot get App Attest tokens).
  enforceAppCheck: process.env.FUNCTIONS_EMULATOR !== "true" && process.env.APP_CHECK !== "off",
  consumeAppCheckToken: false,
};

export function fail(code: "invalid-argument" | "failed-precondition" | "permission-denied" | "not-found" | "resource-exhausted" | "unauthenticated" | "already-exists", message: string): never {
  throw new HttpsError(code, message);
}

/** Returns the caller's uid; rejects anonymous, unauthenticated and suspended callers. */
export async function requireUser(req: CallableRequest, opts: { allowIncomplete?: boolean; allowSuspended?: boolean } = {}): Promise<string> {
  const uid = req.auth?.uid;
  if (!uid) fail("unauthenticated", "سجّل دخولك أولاً");
  const priv = await db.doc(`private/${uid}`).get();
  const p = priv.data();
  if (opts.allowSuspended) return uid;
  if (p?.suspendedUntil && (p.suspendedUntil as Timestamp).toMillis() > Date.now()) {
    fail("permission-denied", "حسابك موقوف مؤقتاً");
  }
  if (p?.bannedForever) fail("permission-denied", "حسابك محظور");
  if (!opts.allowIncomplete && !p?.onboarded) fail("failed-precondition", "أكمل ملفك الشخصي أولاً");
  return uid;
}

export function str(v: unknown, field: string, max = 200): string {
  if (typeof v !== "string" || v.length === 0 || v.length > max) fail("invalid-argument", `${field} غير صالح`);
  return v;
}

export function oneOf<T extends string>(v: unknown, allowed: readonly T[], field: string): T {
  if (typeof v !== "string" || !(allowed as readonly string[]).includes(v)) fail("invalid-argument", `${field} غير صالح`);
  return v as T;
}

/** allowNegative is only for refunds: a refunded buyer who already spent the gems goes into debt. */
export interface GemOp { uid: string; delta: number; reason: string; ref: string; allowNegative?: boolean }

/**
 * Moves gems inside a transaction and writes an immutable ledger entry per op.
 * All reads happen before any write (a Firestore transaction rule). `ref` makes each
 * op idempotent: an op whose ledger entry already exists is skipped.
 */
export async function moveGemsMany(tx: Transaction, ops: GemOp[]): Promise<void> {
  const reads = await Promise.all(ops.map((op) => Promise.all([
    tx.get(db.doc(`private/${op.uid}`)),
    tx.get(db.doc(`private/${op.uid}/ledger/${op.ref}`)),
  ])));
  const balances = new Map<string, number>();
  const writes: Array<() => void> = [];
  ops.forEach((op, i) => {
    const [wallet, entry] = reads[i];
    if (!Number.isInteger(op.delta) || op.delta === 0) throw new Error("bad delta");
    if (entry.exists) return;
    const balance = balances.get(op.uid) ?? ((wallet.data()?.gems as number) ?? 0);
    const next = balance + op.delta;
    if (next < 0 && !op.allowNegative) fail("resource-exhausted", "رصيد المجوهرات ما يكفي");
    balances.set(op.uid, next);
    writes.push(() => {
      tx.set(db.doc(`private/${op.uid}`), { gems: next }, { merge: true });
      tx.set(db.doc(`private/${op.uid}/ledger/${op.ref}`), {
        delta: op.delta, reason: op.reason, balanceAfter: next, at: FieldValue.serverTimestamp(),
      });
    });
  });
  writes.forEach((w) => w());
}

export async function moveGems(tx: Transaction, uid: string, delta: number, reason: string, ref: string, allowNegative = false): Promise<void> {
  await moveGemsMany(tx, [{ uid, delta, reason, ref, allowNegative }]);
}

export function chatIdFor(a: string, b: string): string {
  return a < b ? `${a}_${b}` : `${b}_${a}`;
}

export function pairKey(a: string, b: string): string {
  return chatIdFor(a, b);
}
