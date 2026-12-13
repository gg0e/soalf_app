import { createHash } from "node:crypto";
import { getAuth } from "firebase-admin/auth";
import { db, Timestamp } from "./util";

/** Hashes of the sign-in identities (Apple / Google subject) behind an account. Raw ids are never stored. */
export async function identityHashes(uid: string): Promise<string[]> {
  const user = await getAuth().getUser(uid).catch(() => null);
  return (user?.providerData ?? []).map((p) =>
    createHash("sha256").update(`soalef-ban:${p.providerId}:${p.uid}`).digest("hex"));
}

/** Remembers the identity of a suspended or banned account that deletes itself, so it cannot start fresh. */
export async function rememberRestriction(uid: string, until: Timestamp | null): Promise<void> {
  const hashes = await identityHashes(uid);
  await Promise.all(hashes.map((h) => db.doc(`restrictedIdentities/${h}`).set({ until, at: Timestamp.now() })));
}

/** Returns the restriction carried over from a deleted account, if any. */
export async function carriedRestriction(uid: string): Promise<{ forever: boolean; until?: Timestamp } | null> {
  for (const h of await identityHashes(uid)) {
    const r = (await db.doc(`restrictedIdentities/${h}`).get()).data();
    if (!r) continue;
    if (r.until === null) return { forever: true };
    if ((r.until as Timestamp).toMillis() > Date.now()) return { forever: false, until: r.until };
  }
  return null;
}
