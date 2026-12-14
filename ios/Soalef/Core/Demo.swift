#if PREVIEW
import Foundation
import FirebaseAuth
import FirebaseFirestore

/// Preview builds only (compiled with the PREVIEW flag): the app runs without the server.
/// Firestore is kept offline, so everything lives in the phone's local cache, and the
/// server calls are answered here by writing the same documents the server would.
/// Never part of an App Store build.
@MainActor
enum Demo {
    private static let db = Firestore.firestore()
    private static var now: Timestamp { Timestamp(date: .now) }
    private static var me: String { Auth.auth().currentUser?.uid ?? "" }

    /// Call once, before anything reads Firestore.
    static func start() {
        db.disableNetwork { _ in }
    }

    private struct Persona { let id, name, gender, country: String; let age, avatar: Int }
    private static let personas: [Persona] = [
        .init(id: "demo-noor", name: "نور", gender: "female", country: "IQ", age: 23, avatar: 3),
        .init(id: "demo-ali", name: "علي", gender: "male", country: "IQ", age: 26, avatar: 1),
        .init(id: "demo-sara", name: "سارة", gender: "female", country: "JO", age: 24, avatar: 5),
        .init(id: "demo-yousif", name: "يوسف", gender: "male", country: "SA", age: 28, avatar: 2),
        .init(id: "demo-maryam", name: "مريم", gender: "female", country: "KW", age: 22, avatar: 6),
        .init(id: "demo-hamza", name: "حمزة", gender: "male", country: "EG", age: 25, avatar: 0),
    ]
    private static func isDemo(_ uid: String) -> Bool { uid.hasPrefix("demo-") }

    private static let replies = [
        "هلا والله 👋", "شلونك؟ شنو أخبارك اليوم؟", "منين انت؟", "حلو 😄 وانت شتحب تسوي بوقت فراغك؟",
        "صدگ؟ احچيلي أكثر", "هههههه حلوة", "آني هم أحب السفر، أكثر مكان عجبك وين؟",
        "اي والله معاك حق", "شنو أكثر أكلة تحبها؟", "تمام 🌙", "حچيك حلو، نكمل؟", "😂😂",
    ]

    // MARK: Server calls

    static func handle(_ name: String, _ data: [String: Any]) async throws -> [String: Any] {
        try await Task.sleep(for: .milliseconds(350))   // feels like a network round trip
        switch name {
        case "completeOnboarding": return onboard(data)
        case "findMatch": return try await findMatch(poll: data["poll"] as? Bool ?? false)
        case "endChat", "blockUser":
            if let id = data["chatId"] as? String { db.document("chats/\(id)").updateData(["status": "ended"]) { _ in } }
        case "reportUser":
            if let id = data["chatId"] as? String { db.document("chats/\(id)").updateData(["status": "ended"]) { _ in } }
        case "markRead":
            if let id = data["chatId"] as? String { db.document("chats/\(id)").updateData(["unread.\(me)": 0]) { _ in } }
        case "hideChat":
            if let id = data["chatId"] as? String { db.document("chats/\(id)").updateData(["hiddenFor": FieldValue.arrayUnion([me])]) { _ in } }
        case "deleteMessage":
            if let c = data["chatId"] as? String, let m = data["messageId"] as? String {
                db.document("chats/\(c)/messages/\(m)").updateData(["deleted": true, "text": FieldValue.delete(), "replyTo": FieldValue.delete()]) { _ in }
            }
        case "sendFriendRequest":
            guard let id = data["chatId"] as? String, let peer = try await peerOf(id) else { return [:] }
            makeFriends(peer, chatId: id)
            return ["status": "friends", "chatId": id]
        case "respondFriendRequest":
            let from = data["from"] as? String ?? ""
            db.document("friendRequests/\(from)_\(me)").delete { _ in }
            if data["accept"] as? Bool == true { makeFriends(from, chatId: openChat(with: from, kind: "friend")) }
        case "removeFriend":
            if let uid = data["uid"] as? String { db.document("friends/\(me)/list/\(uid)").delete { _ in } }
        case "updateProfile":
            db.document("profiles/\(me)").updateData(data) { _ in }
        case "deleteAccount":
            db.document("private/\(me)").delete { _ in }; db.document("profiles/\(me)").delete { _ in }
        case "startCall", "getIceServers":
            throw API.Failure(message: "المكالمات تشتغل بعد ربط الخادم")
        case "openSecretMedia":
            throw API.Failure(message: "الصور السرية تشتغل بعد ربط الخادم")
        case "getPurchaseToken", "verifyPurchase", "claimPlusGems":
            throw API.Failure(message: "الشراء يشتغل بعد ربط الخادم")
        default: break   // heartbeat, push tokens, unblock…: nothing to do offline
        }
        return ["ok": true]
    }

    // MARK: Onboarding

    private static func onboard(_ d: [String: Any]) -> [String: Any] {
        let birth = (d["birthDate"] as? String).flatMap { s -> Date? in
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f.date(from: s)
        }
        let age = birth.map { Calendar.current.dateComponents([.year], from: $0, to: .now).year ?? 18 } ?? 18
        db.document("profiles/\(me)").setData([
            "displayName": d["displayName"] ?? "", "gender": d["gender"] ?? "male", "country": d["country"] ?? "IQ",
            "age": age, "avatar": Int.random(in: 0..<8), "plus": false, "lastSeen": now,
        ]) { _ in }
        db.document("private/\(me)").setData(["gems": 120, "onboarded": true]) { _ in }
        db.document("stats/online").setData(["count": 1284, "at": now]) { _ in }
        for p in personas { writeProfile(p) }
        // Something to look at on every tab.
        let sara = personas[2], ali = personas[1]
        makeFriends(sara.id, chatId: openChat(with: sara.id, kind: "friend", greeting: "هلا! شلونك اليوم؟ 🌙"))
        db.document("friendRequests/\(ali.id)_\(me)").setData(["from": ali.id, "to": me, "at": now]) { _ in }
        return ["ok": true]
    }

    private static func writeProfile(_ p: Persona) {
        db.document("profiles/\(p.id)").setData([
            "displayName": p.name, "gender": p.gender, "country": p.country, "age": p.age,
            "avatar": p.avatar, "plus": false, "lastSeen": now,
        ]) { _ in }
    }

    // MARK: Matching

    private static func findMatch(poll: Bool) async throws -> [String: Any] {
        if !poll { return ["status": "waiting"] }   // the app polls again in a few seconds
        let p = personas.filter { $0.id != personas[2].id }.randomElement()!
        writeProfile(p)
        let id = openChat(with: p.id, kind: "random", greeting: replies[0])
        return ["status": "matched", "chatId": id]
    }

    @discardableResult
    private static func openChat(with peer: String, kind: String, greeting: String? = nil) -> String {
        let ref = db.collection("chats").document()
        ref.setData([
            "members": [me, peer], "kind": kind, "status": "active", "msgCount": 0,
            "counts": [me: 0, peer: 0], "unread": [me: 0, peer: 0], "lastMessageAt": now, "startedAt": now,
        ]) { _ in }
        if let greeting { botSays(greeting, in: ref.documentID, from: peer, after: 1.5) }
        return ref.documentID
    }

    private static func makeFriends(_ peer: String, chatId: String) {
        db.document("friends/\(me)/list/\(peer)").setData(["chatId": chatId, "since": now]) { _ in }
        db.document("chats/\(chatId)").updateData(["kind": "friend"]) { _ in }
    }

    private static func peerOf(_ chatId: String) async throws -> String? {
        let snap = try await db.document("chats/\(chatId)").getDocument(source: .cache)
        return (snap.data()?["members"] as? [String])?.first { $0 != me }
    }

    // MARK: Messages

    /// What the server does after each message: update the chat, and let the demo person answer.
    static func messageSent(chatId: String, id: String, data: [String: Any]) {
        let from = data["from"] as? String ?? me
        let type = data["type"] as? String ?? "text"
        let preview = type == "text" ? String((data["text"] as? String ?? "").prefix(80)) : type == "voice" ? "رسالة صوتية" : "صورة"
        db.document("chats/\(chatId)").updateData([
            "lastMessage": ["id": id, "from": from, "preview": preview, "type": type],
            "lastMessageAt": now, "msgCount": FieldValue.increment(Int64(1)),
            "counts.\(from)": FieldValue.increment(Int64(1)), "hiddenFor": [],
        ]) { _ in }
        guard from == me else { return }
        Task {
            guard let peer = try? await peerOf(chatId), isDemo(peer) else { return }
            let chat = try? await db.document("chats/\(chatId)").getDocument(source: .cache)
            guard chat?.data()?["status"] as? String == "active" else { return }
            botSays(replies.randomElement()!, in: chatId, from: peer, after: 1.2)
        }
    }

    private static func botSays(_ text: String, in chatId: String, from peer: String, after delay: Double) {
        Task {
            try? await Task.sleep(for: .seconds(delay))
            db.document("chats/\(chatId)").updateData(["typing.\(peer)": now]) { _ in }
            try? await Task.sleep(for: .seconds(Double.random(in: 1.5...3)))
            let ref = db.collection("chats/\(chatId)/messages").document()
            let msg: [String: Any] = ["from": peer, "type": "text", "text": text, "at": now]
            ref.setData(msg) { _ in }
            messageSent(chatId: chatId, id: ref.documentID, data: msg)
            db.document("chats/\(chatId)").updateData(["unread.\(me)": FieldValue.increment(Int64(1)), "typing.\(peer)": FieldValue.delete()]) { _ in }
        }
    }
}
#endif
