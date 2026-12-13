import { test, before, after, beforeEach } from "node:test";
import assert from "node:assert";
import { readFileSync } from "node:fs";
import { initializeTestEnvironment, assertFails, assertSucceeds } from "@firebase/rules-unit-testing";
import { doc, getDoc, setDoc, updateDoc, serverTimestamp, addDoc, collection } from "firebase/firestore";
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
    await setDoc(doc(db, "chats/c1"), { members: ["alice", "bob"], status: "active", kind: "random" });
    await setDoc(doc(db, "chats/c2"), { members: ["alice", "bob"], status: "ended", kind: "random" });
    await setDoc(doc(db, "calls/k1"), { members: ["alice", "bob"], status: "ringing" });
  });
});
const as = (uid) => env.authenticatedContext(uid).firestore();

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
  await assertFails(setDoc(doc(c, "m1"), { from: "alice", type: "image", media: { path: "chat/OTHER/m1/a.jpg", secret: false }, at: serverTimestamp() }));
  await assertSucceeds(setDoc(doc(c, "m2"), { from: "alice", type: "image", media: { path: "chat/c1/m2/a.jpg", secret: true }, at: serverTimestamp() }));
});
test("messages cannot be edited or deleted by clients", async () => {
  await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), "chats/c1/messages/m"), { from: "alice", type: "text", text: "a" }));
  await assertFails(updateDoc(doc(as("alice"), "chats/c1/messages/m"), { text: "b" }));
  await assertFails(updateDoc(doc(as("bob"), "chats/c1/messages/m"), { viewedAt: 1 }));
});
test("call signaling limited to members and allowed fields", async () => {
  await assertSucceeds(updateDoc(doc(as("bob"), "calls/k1"), { answer: { sdp: "x" }, status: "accepted" }));
  await assertFails(updateDoc(doc(as("bob"), "calls/k1"), { members: ["bob", "eve"] }));
  await assertFails(updateDoc(doc(as("eve"), "calls/k1"), { status: "ended" }));
});
test("secret media cannot be downloaded directly; normal media can", async () => {
  const st = env.authenticatedContext("alice").storage();
  await assertSucceeds(uploadBytes(ref(st, "chat/c1/m2/a.jpg"), new Uint8Array([1, 2, 3]), { contentType: "image/jpeg", customMetadata: { secret: "true", uploader: "alice" } }));
  await assertSucceeds(uploadBytes(ref(st, "chat/c1/m3/b.jpg"), new Uint8Array([1, 2, 3]), { contentType: "image/jpeg", customMetadata: { secret: "false", uploader: "alice" } }));
  const bobSt = env.authenticatedContext("bob").storage();
  await assertFails(getBytes(ref(bobSt, "chat/c1/m2/a.jpg")));
  await assertSucceeds(getBytes(ref(bobSt, "chat/c1/m3/b.jpg")));
  await assertFails(getBytes(ref(env.authenticatedContext("eve").storage(), "chat/c1/m3/b.jpg")));
  await assertFails(uploadBytes(ref(st, "chat/c1/m4/x.exe"), new Uint8Array([1]), { contentType: "application/octet-stream", customMetadata: { secret: "false", uploader: "alice" } }));
  await assertFails(uploadBytes(ref(st, "chat/c2/m5/x.jpg"), new Uint8Array([1]), { contentType: "image/jpeg", customMetadata: { secret: "false", uploader: "alice" } }));
});
