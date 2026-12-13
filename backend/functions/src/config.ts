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

/** Reports from distinct users within 24h that trigger an automatic 24h suspension. */
export const AUTO_SUSPEND_REPORTS = 5;

/** A waiting match request older than this is treated as abandoned. */
export const QUEUE_TTL_MS = 60_000;

/** Signed link lifetime for one-time ("secret") media. */
export const SECRET_MEDIA_URL_TTL_MS = 30_000;

export const MAX_TEXT_LENGTH = 2000;
