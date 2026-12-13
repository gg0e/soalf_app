import Foundation

/// Must match backend/functions/src/countries.ts.
enum Countries {
    static let codes: [String] = [
        "IQ", "SA", "KW", "AE", "QA", "BH", "OM", "YE", "JO", "SY", "LB", "PS", "EG", "SD", "LY", "TN", "DZ", "MA", "MR", "SO", "DJ", "KM",
        "TR", "IR", "US", "CA", "GB", "DE", "FR", "NL", "BE", "SE", "NO", "DK", "FI", "AT", "CH", "IT", "ES", "PT", "IE", "GR", "PL", "RU", "UA",
        "AU", "NZ", "IN", "PK", "BD", "MY", "ID", "SG", "JP", "KR", "CN", "BR", "AR", "MX", "ZA", "NG", "KE", "OTHER",
    ]
    private static let arabic = Locale(identifier: "ar")

    static func name(_ code: String) -> String {
        code == "OTHER" ? "دولة أخرى" : (arabic.localizedString(forRegionCode: code) ?? code)
    }

    static func flag(_ code: String) -> String {
        guard code.count == 2 else { return "🌍" }
        return code.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(String.init).joined()
    }

    /// Arab countries first, then the rest alphabetically by Arabic name.
    static var sorted: [String] {
        let arab = Array(codes.prefix(22))
        let rest = codes.dropFirst(22).filter { $0 != "OTHER" }.sorted { name($0) < name($1) }
        return arab + rest + ["OTHER"]
    }
}
