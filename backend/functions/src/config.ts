// Business constants. The client never decides prices, costs or balances:
// every value that touches gems lives here, on the server.

export const BUNDLE_ID = "com.soalef.app";

/** Gems granted per consumable product (App Store product id -> gems). */
export const GEM_PRODUCTS: Record<string, number> = {
  "com.soalef.gems.100": 100,
  "com.soalef.gems.550": 550,
  "com.soalef.gems.1200": 1200,
  "com.soalef.gems.3000": 3000,
};

/** Auto-renewable subscriptions and the gems each renewal grants. */
export const PLUS_PRODUCTS: Record<string, { monthlyGems: number }> = {
  "com.soalef.plus.monthly": { monthlyGems: 500 },
  "com.soalef.plus.yearly": { monthlyGems: 500 },
};

/** Gems charged when a match is made with a gender or country filter. */
export const FILTER_MATCH_COST = 5;
/** Plus members match with filters for free. */
export const PLUS_FREE_FILTERS = true;

/** Gems every new account starts with. */
export const WELCOME_GEMS = 30;

export const NAME_MIN = 3;
export const NAME_MAX = 20;
export const NAME_COOLDOWN_DAYS = 7;
export const MIN_AGE = 18;

/** Distinct trusted reporters within 24h that trigger an automatic 24h suspension. */
export const AUTO_SUSPEND_REPORTS = 5;
/** Lower threshold for "minor" and "threat" reports. */
export const AUTO_SUSPEND_URGENT_REPORTS = 3;
/** A reporter's account must be at least this old for the report to count towards suspension. */
export const TRUSTED_REPORTER_AGE_MS = 24 * 3_600_000;

/** A waiting match request older than this is treated as abandoned. */
export const QUEUE_TTL_MS = 20_000;
/** The app re-polls findMatch this often while searching (keeps its queue entry fresh). */
export const QUEUE_POLL_MS = 6_000;

/** Signed link lifetime for one-time ("secret") media. */
export const SECRET_MEDIA_URL_TTL_MS = 30_000;

export const MAX_TEXT_LENGTH = 2000;

/** Random chats unlock photos and voice notes after each person sent this many messages. */
export const MEDIA_UNLOCK_PER_MEMBER = 5;
/** Uploads allowed per user per hour; more are deleted. */
export const UPLOADS_PER_HOUR = 60;
/** Minimum gap between push notifications for the same chat and recipient. */
export const PUSH_THROTTLE_MS = 4_000;

/** "Online now" window; the app pings every 4 minutes while open. */
export const ONLINE_WINDOW_MS = 5 * 60_000;

/** A ringing call nobody answered is marked missed after this long. */
export const CALL_RING_MS = 45_000;

/**
 * Sandbox (TestFlight / App Review) purchases are free, so they may credit at most this many
 * gems per account in total. Enough to verify the store works, useless for abuse.
 */
export const SANDBOX_GEM_CAP = 200;

/**
 * Clearly-labelled demo partner that answers when nobody is online (DEMO_BOT=on in functions/.env).
 * Keep it on during App Review, so the reviewer can try a full chat.
 */
export const BOT_UID = "soalef-bot";
export const BOT_AFTER_MS = 12_000;
export const demoBotEnabled = () => (process.env.DEMO_BOT ?? "on") === "on";
