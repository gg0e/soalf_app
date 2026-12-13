import { test, before, after, beforeEach } from "node:test";
import assert from "node:assert";
import { readFileSync } from "node:fs";
import { initializeTestEnvironment, assertFails, assertSucceeds } from "@firebase/rules-unit-testing";
import { doc, getDoc, setDoc, updateDoc, serverTimestamp, collection, writeBatch } from "firebase/firestore";
import { ref, uploadBytes, getBytes } from "firebase/storage";

let env;
before(async () => {
  env = await initializeTestEnvironment({
    projectId: "demo-soalef",
    firestore: { rules: readFileSync("../firestore.rules", "utf8"), host: "127.0.0.1", port: 8080 },
    storage: { rules: readFileSync("../storage.rules", "utf8"), host: "127.0.0.1", port: 9199 },
  });
});
after(() => env.cleanup());
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, "private/alice"), { gems: 30, onboarded: true });
    await setDoc(doc(db, "profiles/alice"), { displayName: "alice" });
    await setDoc(doc(db, "chats/c1"), { members: ["alice", "bob"], status: "active", kind: "random", msgCount: 12, counts: { alice: 6, bob: 6 } });
    await setDoc(doc(db, "chats/c3"), { members: ["alice", "bob"], status: "active", kind: "random", msgCount: 12, counts: { alice: 12, bob: 0 } });
    await setDoc(doc(db, "chats/c2"), { members: ["alice", "bob"], status: "ended", kind: "random" });
    await setDoc(doc(db, "calls/k1"), { members: ["alice", "bob"], caller: "alice", callee: "bob", status: "ringing" });
  });
});
const as = (uid) => env.authenticatedContext(uid).firestore();
// Every message is sent together with the sender's rate marker, as the app does.
const send = (db, uid, path, data, id) => {
  const b = writeBatch(db);
  const c = collection(db, path);
  const ref = id ? doc(c, id) : doc(c);
  b.set(ref, data);
  b.set(doc(db, `rate/${uid}`), { lastAt: serverTimestamp(), lastMsg: ref.id });
  return b.commit();
};
const addDoc = (c, data) => send(c.firestore, data.from === "bob" ? "alice" : data.from, c.path, data);

test("gems cannot be written by the owner", async () => {
  await assertFails(updateDoc(doc(as("alice"), "private/alice"), { gems: 999999 }));
  await assertFails(setDoc(doc(as("alice"), "private/alice/ledger/x"), { delta: 1000 }));
});
test("wallet is private to its owner", async () => {
  await assertSucceeds(getDoc(doc(as("alice"), "private/alice")));
  await assertFails(getDoc(doc(as("bob"), "private/alice")));
});
test("profiles are read-only for clients", async () => {
  await assertSucceeds(getDoc(doc(as("bob"), "profiles/alice")));
  await assertFails(updateDoc(doc(as("alice"), "profiles/alice"), { plus: true }));
});
test("subscriptions, transactions and queue are server-only", async () => {
  await assertFails(setDoc(doc(as("alice"), "transactions/t1"), { uid: "alice" }));
  await assertFails(getDoc(doc(as("alice"), "transactions/t1")));
  await assertFails(setDoc(doc(as("alice"), "queue/alice"), { at: 1 }));
  await assertFails(setDoc(doc(as("alice"), "chats/c9"), { members: ["alice", "x"] }));
});
test("members can send valid text to an active chat", async () => {
  await assertSucceeds(addDoc(collection(as("alice"), "chats/c1/messages"), { from: "alice", type: "text", text: "هلا", at: serverTimestamp() }));
});
test("cannot impersonate, spoof time, send to ended chat, or join others' chats", async () => {
  await assertFails(addDoc(collection(as("alice"), "chats/c1/messages"), { from: "bob", type: "text", text: "x", at: serverTimestamp() }));
  await assertFails(addDoc(collection(as("alice"), "chats/c1/messages"), { from: "alice", type: "text", text: "x", at: new Date(0) }));
  await assertFails(addDoc(collection(as("alice"), "chats/c2/messages"), { from: "alice", type: "text", text: "x", at: serverTimestamp() }));
  await assertFails(addDoc(collection(as("eve"), "chats/c1/messages"), { from: "eve", type: "text", text: "x", at: serverTimestamp() }));
  await assertFails(getDoc(doc(as("eve"), "chats/c1")));
});
test("message shape is enforced", async () => {
  const c = collection(as("alice"), "chats/c1/messages");
  await assertFails(addDoc(c, { from: "alice", type: "text", text: "x".repeat(2001), at: serverTimestamp() }));
  await assertFails(addDoc(c, { from: "alice", type: "text", text: "x", gems: 5, at: serverTimestamp() }));
  const db = as("alice");
  await assertFails(send(db, "alice", "chats/c1/messages", { from: "alice", type: "image", media: { path: "chat/OTHER/m1/file.jpg", secret: false }, at: serverTimestamp() }, "m1"));
  await assertFails(send(db, "alice", "chats/c1/messages", { from: "alice", type: "text", text: "x", replyTo: { huge: "x" }, at: serverTimestamp() }));
  await assertFails(send(db, "alice", "chats/c1/messages", { from: "alice", type: "video", media: { path: "chat/c1/m6/file.jpg", secret: false }, at: serverTimestamp() }, "m6"));
  await assertSucceeds(send(db, "alice", "chats/c1/messages", { from: "alice", type: "image", media: { path: "chat/c1/m2/file.jpg", secret: true }, at: serverTimestamp() }, "m2"));
});
test("replies: short quoted preview only", async () => {
  const db = as("alice");
  await assertSucceeds(send(db, "alice", "chats/c1/messages", { from: "alice", type: "text", text: "اي", replyTo: { id: "m1", from: "bob", preview: "شلونك؟" }, at: serverTimestamp() }));
  await new Promise((r) => setTimeout(r, 700));
  await assertFails(send(db, "alice", "chats/c1/messages", { from: "alice", type: "text", text: "x", replyTo: { id: "m1", from: "bob", preview: "x".repeat(121) }, at: serverTimestamp() }));
  await new Promise((r) => setTimeout(r, 700));
  await assertFails(send(db, "alice", "chats/c1/messages", { from: "alice", type: "text", text: "x", replyTo: { id: "m1", from: "bob", preview: "x", gems: 1 }, at: serverTimestamp() }));
});
test("media is locked in a new random chat", async () => {
  await assertFails(send(as("alice"), "alice", "chats/c3/messages", { from: "alice", type: "image", media: { path: "chat/c3/m7/file.jpg", secret: false }, at: serverTimestamp() }, "m7"));
});
test("messages need the rate marker and are throttled", async () => {
  const db = as("alice");
  await assertFails(setDoc(doc(collection(db, "chats/c1/messages")), { from: "alice", type: "text", text: "no marker", at: serverTimestamp() }));
  await assertSucceeds(send(db, "alice", "chats/c1/messages", { from: "alice", type: "text", text: "1", at: serverTimestamp() }));
  await assertFails(send(db, "alice", "chats/c1/messages", { from: "alice", type: "text", text: "2", at: serverTimestamp() }));
  await assertFails(setDoc(doc(db, "rate/bob"), { lastAt: serverTimestamp(), lastMsg: "x" }));
});
test("one batch cannot carry several messages", async () => {
  const db = as("alice");
  const b = writeBatch(db);
  const c = collection(db, "chats/c1/messages");
  const m1 = doc(c), m2 = doc(c);
  b.set(m1, { from: "alice", type: "text", text: "1", at: serverTimestamp() });
  b.set(m2, { from: "alice", type: "text", text: "2", at: serverTimestamp() });
  b.set(doc(db, "rate/alice"), { lastAt: serverTimestamp(), lastMsg: m1.id });
  await assertFails(b.commit());
});
test("call candidates: own numbered ids only, live calls only", async () => {
  const db = as("alice");
  const cand = { from: "alice", candidate: "c", sdpMid: "0", sdpMLineIndex: 0 };
  await assertSucceeds(setDoc(doc(db, "calls/k1/candidates/alice_0"), cand));
  await assertFails(setDoc(doc(db, "calls/k1/candidates/alice_100"), cand));
  await assertFails(setDoc(doc(db, "calls/k1/candidates/random"), cand));
});
test("typing: own key only, nothing else on the chat", async () => {
  await assertSucceeds(updateDoc(doc(as("alice"), "chats/c1"), { "typing.alice": serverTimestamp() }));
  await assertFails(updateDoc(doc(as("alice"), "chats/c1"), { "typing.bob": serverTimestamp() }));
  await assertFails(updateDoc(doc(as("alice"), "chats/c1"), { status: "ended", "typing.alice": serverTimestamp() }));
  await assertFails(updateDoc(doc(as("eve"), "chats/c1"), { "typing.eve": serverTimestamp() }));
});
test("messages cannot be edited or deleted by clients", async () => {
  await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), "chats/c1/messages/m"), { from: "alice", type: "text", text: "a" }));
  await assertFails(updateDoc(doc(as("alice"), "chats/c1/messages/m"), { text: "b" }));
  await assertFails(updateDoc(doc(as("bob"), "chats/c1/messages/m"), { viewedAt: 1 }));
});
test("call signaling limited to members and allowed fields", async () => {
  await assertSucceeds(updateDoc(doc(as("bob"), "calls/k1"), { answer: { sdp: "x" }, status: "accepted" }));
  await assertFails(updateDoc(doc(as("bob"), "calls/k1"), { offer: { sdp: "evil" } }));
  await assertFails(updateDoc(doc(as("bob"), "calls/k1"), { members: ["bob", "eve"] }));
  await assertFails(updateDoc(doc(as("eve"), "calls/k1"), { status: "ended" }));
});
test("media: uploads checked, readable only after moderation, secret never directly", async () => {
  const st = env.authenticatedContext("alice").storage();
  const meta = (secret) => ({ contentType: "image/jpeg", customMetadata: { secret, uploader: "alice" } });
  await assertSucceeds(uploadBytes(ref(st, "chat/c1/m2/file.jpg"), new Uint8Array([1, 2, 3]), meta("true")));
  await assertSucceeds(uploadBytes(ref(st, "chat/c1/m3/file.jpg"), new Uint8Array([1, 2, 3]), meta("false")));
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), "chats/c1/messages/m2"), { from: "alice", moderated: true });
    await setDoc(doc(ctx.firestore(), "chats/c1/messages/m3"), { from: "alice" });
  });
  const bobSt = env.authenticatedContext("bob").storage();
  await assertFails(getBytes(ref(bobSt, "chat/c1/m2/file.jpg")));     // secret
  await assertFails(getBytes(ref(bobSt, "chat/c1/m3/file.jpg")));     // not moderated yet
  await env.withSecurityRulesDisabled((ctx) => updateDoc(doc(ctx.firestore(), "chats/c1/messages/m3"), { moderated: true }));
  await assertSucceeds(getBytes(ref(bobSt, "chat/c1/m3/file.jpg")));
  await assertFails(getBytes(ref(env.authenticatedContext("eve").storage(), "chat/c1/m3/file.jpg")));
  await assertFails(uploadBytes(ref(st, "chat/c1/m4/file.exe"), new Uint8Array([1]), { contentType: "application/octet-stream", customMetadata: { secret: "false", uploader: "alice" } }));
  await assertFails(uploadBytes(ref(st, "chat/c2/m5/file.jpg"), new Uint8Array([1]), meta("false")));   // ended chat
  await assertFails(uploadBytes(ref(st, "chat/c3/m8/file.jpg"), new Uint8Array([1]), meta("false")));   // media locked
  await assertFails(uploadBytes(ref(st, "chat/c1/m3/file.jpg"), new Uint8Array([1]), meta("false")));   // message exists
});
