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
    var bot: Bool?

    var isBot: Bool { bot == true }
    /// The app pings every 4 minutes while open; the server window is 5 minutes.
    var isOnline: Bool { (lastSeen?.dateValue().timeIntervalSinceNow ?? -999) > -300 }
    var countryName: String { Countries.name(country) }
}

/// The signed-in user's private document. Read-only on the client: only the server writes it.
struct PrivateData: Codable, Equatable {
    var gems: Int = 0
    var onboarded: Bool = false
    var plusUntil: Timestamp?
    var plusClaimedAt: Timestamp?
    var suspendedUntil: Timestamp?
    var bannedForever: Bool?

    var isPlus: Bool { (plusUntil?.dateValue() ?? .distantPast) > .now }
    var canClaimPlusGems: Bool {
        isPlus && (plusClaimedAt?.dateValue() ?? .distantPast) < .now.addingTimeInterval(-30 * 86_400)
    }
}

struct LastMessage: Codable, Equatable {
    var id: String?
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
    var typing: [String: Timestamp]?
    var msgCount: Int?
    var counts: [String: Int]?
    var hiddenFor: [String]?

    /// Messages each person must send before photos and voice notes open (server-enforced).
    static let mediaUnlockCount = 5

    func peer(of me: String) -> String { members.first { $0 != me } ?? me }
    var isActive: Bool { status == "active" }
    /// Photos and voice notes open in random chats after a real conversation (server-enforced).
    var mediaUnlocked: Bool {
        kind == "friend" || members.allSatisfy { (counts?[$0] ?? 0) >= Self.mediaUnlockCount }
    }
    /// How many more messages `uid` must send before media opens.
    func messagesToUnlock(_ uid: String) -> Int { max(0, Self.mediaUnlockCount - (counts?[uid] ?? 0)) }
    func isHidden(for me: String) -> Bool { hiddenFor?.contains(me) == true }
    func isTyping(_ uid: String, now: Date = .now) -> Bool {
        guard let t = typing?[uid]?.dateValue() else { return false }
        return now.timeIntervalSince(t) < 5
    }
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
    var type: String            // "text" | "image" | "voice"
    var text: String?
    var media: MediaInfo?
    @ServerTimestamp var at: Timestamp?
    var viewedAt: Timestamp?
    var flagged: Bool?
    var flagReason: String?
    var moderated: Bool?
    var replyTo: ReplyRef?
    var deleted: Bool?

    var isDeleted: Bool { deleted == true }
    /// Short text used when quoting this message in a reply.
    /// Must match quoteOf() on the server, which rewrites any quote that differs.
    var quotePreview: String {
        if isDeleted { return "رسالة محذوفة" }
        if flagged == true { return "رسالة مخفية" }
        switch type {
        case "text": return String((text ?? "").prefix(120))
        case "voice": return "رسالة صوتية"
        default: return media?.secret == true ? "صورة سرية" : "صورة"
        }
    }
}

struct ReplyRef: Codable, Equatable {
    var id: String
    var from: String
    var preview: String
}

struct BlockedUser: Codable, Identifiable {
    @DocumentID var id: String?
    var name: String?
    var at: Timestamp?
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
