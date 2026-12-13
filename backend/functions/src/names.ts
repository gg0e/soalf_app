import { NAME_MAX, NAME_MIN } from "./config";

// Words that may not appear in a display name. Matching is done on a normalised form,
// so tashkeel, tatweel, letter variants and spacing tricks do not slip through.
const BLOCKED = [
  "admin", "support", "soalef", "سوالف", "الدعم", "ادمن", "مشرف",
  "sex", "porn", "xxx", "nude", "سكس", "نيك", "زب", "كس", "شرموط", "قحب", "عاهر", "منيوك", "طيز",
  "snap", "insta", "telegram", "whatsapp", "سناب", "انستا", "تليگرام", "تلغرام", "واتساب",
];

const ARABIC = /[؀-ۿ]/;
const LATIN = /[A-Za-z]/;
// Arabic letters plus the ones Iraqi/Kurdish/Persian names use: گ چ پ ڤ ک ی ژ ە.
const ALLOWED = /^[ء-يگچپڤکیژە٠-٩A-Za-z0-9 _.]+$/;

export function normalise(s: string): string {
  return s
    .toLowerCase()
    .replace(/[ً-ٰٟـ]/g, "") // tashkeel + tatweel
    .replace(/[إأآا]/g, "ا").replace(/[ىی]/g, "ي").replace(/[کگ]/g, "ك").replace(/چ/g, "ج").replace(/پ/g, "ب").replace(/ڤ/g, "ف").replace(/ژ/g, "ز").replace(/ە/g, "ه").replace(/ة/g, "ه").replace(/ؤ/g, "و").replace(/ئ/g, "ي")
    .replace(/[0@]/g, "o").replace(/1/g, "i").replace(/3/g, "e").replace(/\$/g, "s")
    .replace(/[\s_.\-]+/g, "");
}

/** Returns an Arabic error message, or null when the name is acceptable. */
export function validateName(raw: string): string | null {
  const name = raw.trim().replace(/\s+/g, " ");
  if (name.length < NAME_MIN) return `الاسم لازم يكون ${NAME_MIN} أحرف أو أكثر`;
  if (name.length > NAME_MAX) return `الاسم لازم ما يتجاوز ${NAME_MAX} حرف`;
  if (!ALLOWED.test(name)) return "الاسم يحتوي رموز غير مسموحة";
  if (ARABIC.test(name) && LATIN.test(name)) return "لا تخلط عربي وإنگليزي بنفس الاسم";
  if (/\d{4,}/.test(name)) return "ممنوع أرقام هواتف أو حسابات بالاسم";
  // Long words are blocked anywhere in the name; short ones (≤3 letters) only as a whole word,
  // so real names such as «زبيدة» or «كسرى» stay allowed.
  const n = normalise(name);
  const words = name.split(" ").map(normalise);
  const hit = BLOCKED.find((w) => {
    const b = normalise(w);
    return b.length <= 3 ? (words.includes(b) || n === b) : n.includes(b);
  });
  if (hit) return "الاسم مخالف، اختار اسم ثاني";
  return null;
}

export function cleanName(raw: string): string {
  return raw.trim().replace(/\s+/g, " ");
}
