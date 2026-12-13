// ISO 3166-1 alpha-2 codes accepted for a profile's country. The app shows Arabic names.
export const COUNTRIES = [
  "IQ", "SA", "KW", "AE", "QA", "BH", "OM", "YE", "JO", "SY", "LB", "PS", "EG", "SD", "LY", "TN", "DZ", "MA", "MR", "SO", "DJ", "KM",
  "TR", "IR", "US", "CA", "GB", "DE", "FR", "NL", "BE", "SE", "NO", "DK", "FI", "AT", "CH", "IT", "ES", "PT", "IE", "GR", "PL", "RU", "UA",
  "AU", "NZ", "IN", "PK", "BD", "MY", "ID", "SG", "JP", "KR", "CN", "BR", "AR", "MX", "ZA", "NG", "KE", "OTHER",
] as const;
export type Country = (typeof COUNTRIES)[number];
