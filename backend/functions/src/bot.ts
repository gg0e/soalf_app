import { db, FieldValue } from "./util";
import { BOT_UID } from "./config";

/**
 * Demo partner shown when nobody is online. It always says it is a bot, so nobody is misled,
 * and it lets App Review (and the first users) try a complete chat.
 */
let profileReady = false;
export async function ensureBotProfile(): Promise<void> {
  if (profileReady) return;
  await db.doc(`profiles/${BOT_UID}`).set({
    displayName: "سوالف بوت 🤖", gender: "male", country: "IQ", avatar: 0, plus: false, bot: true,
    lastSeen: FieldValue.serverTimestamp(),
  }, { merge: true });
  profileReady = true;
}

const REPLIES = [
  "حلو! شنو أكثر شي يونّسك بيومك؟",
  "صدگ؟ احچيلي أكثر 😄",
  "أني أحب السوالف عن السفر والأكل. إنت شنو تحب؟",
  "تدري؟ تگدر تضيف أي شخص تحب سالفته كصديق، وبعدها تتصلون صوت.",
  "إذا أحد ضايقك، من القائمة فوگ تگدر تبلّغ أو تحظر فوراً.",
  "بعد ١٠ رسائل تنفتح الصور والرسائل الصوتية بالسالفة.",
  "هسه ماكو ناس كثير متصلين، جرّب سالفة جديدة بعد شوية وراح تلگه أحد حقيقي 🙌",
];

async function say(chatId: string, text: string) {
  await db.collection(`chats/${chatId}/messages`).add({
    from: BOT_UID, type: "text", text, at: FieldValue.serverTimestamp(),
  });
}

export async function botGreeting(chatId: string): Promise<void> {
  await say(chatId, "هلا 👋 أني سوالف بوت، مو شخص حقيقي. ماكو أحد متصل هسه، فخليني أسولف وياك لحد ما يجي أحد.");
}

/** Called for every user message in a chat with the bot. */
export async function botReply(chatId: string, msgCount: number): Promise<void> {
  await say(chatId, REPLIES[Math.max(0, Math.floor(msgCount / 2)) % REPLIES.length]);
}
