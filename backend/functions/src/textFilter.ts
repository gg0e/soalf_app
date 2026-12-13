import { normalise } from "./names";

// Words hidden in chat messages (matched on the normalised text, whole words for short ones).
const SEXUAL = ["سكس", "نيك", "نيچ", "زب", "كس", "طيز", "شرموط", "قحب", "عاهر", "منيوك", "porn", "sex", "nude", "nudes", "xxx", "dick", "pussy"];

/** Returns a reason when a chat message must be hidden, or null. */
export function textViolation(raw: string): string | null {
  const text = raw.toLowerCase();
  // Contact details: random chat is anonymous; moving people off-platform is how abuse starts.
  const digits = text.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[\s\-.()+]/g, "");
  if (/\d{8,}/.test(digits)) return "phone";
  if (/(https?:\/\/|www\.|\b[a-z0-9-]+\.(com|net|org|me|io|app|ly|gg)\b|t\.me\/|wa\.me\/)/i.test(text)) return "link";
  if (/(^|\s)@[a-z0-9_.]{3,}/i.test(text) || /(snap|insta|telegram|سناب|انستا|تيليگرام|تلغرام)\s*[:：]?\s*[a-z0-9_.@]{3,}/i.test(text)) return "handle";
  const words = raw.split(/[^\p{L}\p{N}]+/u).map(normalise).filter(Boolean);
  const all = normalise(raw);
  for (const w of SEXUAL) {
    const b = normalise(w);
    if (b.length <= 3 ? words.includes(b) : all.includes(b)) return "sexual";
  }
  return null;
}
