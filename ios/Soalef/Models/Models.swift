import Foundation
import FirebaseFirestore

struct Profile: Codable, Identifiable, Equatable {
    @DocumentID var id: String?
    var displayName: String
    var gender: String
    var country: String
    var age: Int?
    var avatar: Int
    var plus: Bool
    var lastSeen: Timestamp?

    var isOnline: Bool { (lastSeen?.dateValue().timeIntervalSinceNow ?? -999) > -120 }
    var countryName: String { Countries.name(country) }
}

/// The signed-in user's private document. Read-only on the client: only the server writes it.
struct PrivateData: Codable, Equatable {
    var gems: Int = 0
    var onboarded: Bool = false
    var plusUntil: Timestamp?
    var plusClaimedAt: Timestamp?
    var suspendedUntil: Timestamp?

    var isPlus: Bool { (plusUntil?.dateValue() ?? .distantPast) > .now }
    var canClaimPlusGems: Bool {
        isPlus && (plusClaimedAt?.dateValue() ?? .distantPast) < .now.addingTimeInterval(-30 * 86_400)
    }
}

struct LastMessage: Codable, Equatable {
    var from: String
    var preview: String
    var type: String
}

struct Chat: Codable, Identifiable, Equatable {
    @DocumentID var id: String?
    var members: [String]
    var kind: String            // "random" | "friend"
    var status: String          // "active" | "ended"
    var lastMessage: LastMessage?
    var lastMessageAt: Timestamp?
    var unread: [String: Int]?
    var readAt: [String: Timestamp]?

    func peer(of me: String) -> String { members.first { $0 != me } ?? me }
    var isActive: Bool { status == "active" }
}

struct MediaInfo: Codable, Equatable {
    var path: String
    var secret: Bool
    var durationMs: Int?
    var width: Int?
    var height: Int?
}

struct Message: Codable, Identifiable, Equatable {
    @DocumentID var id: String?
    var from: String
    var type: String            // "text" | "image" | "video" | "voice"
    var text: String?
    var media: MediaInfo?
    @ServerTimestamp var at: Timestamp?
    var viewedAt: Timestamp?
    var flagged: Bool?
}

struct Friend: Codable, Identifiable {
    @DocumentID var id: String?
    var chatId: String
    var since: Timestamp?
}

struct FriendRequest: Codable, Identifiable {
    @DocumentID var id: String?
    var from: String
    var to: String
    var at: Timestamp?
}

enum ReportReason: String, CaseIterable, Identifiable {
    case harassment, threat, minor, nudity, spam, fake, hate, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .harassment: "تحرش أو مضايقة"
        case .threat: "تهديد أو ابتزاز"
        case .minor: "عمره أقل من ١٨"
        case .nudity: "محتوى غير لائق"
        case .spam: "رسائل مزعجة أو إعلانات"
        case .fake: "حساب مزيف"
        case .hate: "خطاب كراهية"
        case .other: "سبب آخر"
        }
    }
}
