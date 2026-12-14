import Foundation
import FirebaseFirestore
import FirebaseStorage
import UIKit

@MainActor @Observable
final class ChatModel {
    let chatId: String
    let me: String
    private(set) var chat: Chat?
    private(set) var peer: Profile?
    private(set) var messages: [Message] = []
    private(set) var isFriend = false
    private(set) var requestSent = false
    var error: String?
    var notice: String?
    var uploading = false
    /// The message the next send replies to.
    var replyingTo: Message?

    private let db = Firestore.firestore()
    private var listeners: [ListenerRegistration] = []

    init(chatId: String, me: String) {
        self.chatId = chatId
        self.me = me
    }

    var peerId: String? { chat?.peer(of: me) }

    func start() {
        guard listeners.isEmpty else { return }
        listeners.append(db.document("chats/\(chatId)").addSnapshotListener { [weak self] snap, _ in
            guard let self, let chat = try? snap?.data(as: Chat.self) else { return }
            let first = self.chat == nil
            self.chat = chat
            if first { self.loadPeer(chat.peer(of: self.me)) }
            self.markRead()
        })
        listeners.append(db.collection("chats/\(chatId)/messages").order(by: "at").limit(toLast: 200)
            .addSnapshotListener { [weak self] snap, _ in
                guard let self, let docs = snap?.documents else { return }
                self.messages = docs.compactMap { try? $0.data(as: Message.self) }
            })
    }

    func stop() { listeners.forEach { $0.remove() }; listeners.removeAll() }

    private func loadPeer(_ uid: String) {
        listeners.append(db.document("profiles/\(uid)").addSnapshotListener { [weak self] snap, _ in
            self?.peer = try? snap?.data(as: Profile.self)
        })
        listeners.append(db.document("friends/\(me)/list/\(uid)").addSnapshotListener { [weak self] snap, _ in
            self?.isFriend = snap?.exists == true
        })
    }

    private var lastRead = Date.distantPast
    private func markRead() {
        guard (chat?.unread?[me] ?? 0) > 0, Date().timeIntervalSince(lastRead) > 2 else { return }
        lastRead = .now
        Task { try? await API.call("markRead", ["chatId": chatId]) }
    }

    // MARK: Sending

    /// Every message travels in a batch with the sender's rate marker; the server rules
    /// reject messages sent faster than one every 600 ms.
    private var lastSent = Date.distantPast
    /// Server time in real builds; the phone's clock in the offline preview build.
    private var stamp: Any {
        #if PREVIEW
        Timestamp(date: .now)
        #else
        FieldValue.serverTimestamp()
        #endif
    }

    private func commit(_ ref: DocumentReference, _ data: [String: Any]) async throws {
        #if PREVIEW
        ref.setData(data) { _ in }   // offline: lands in the local cache at once
        Demo.messageSent(chatId: chatId, id: ref.documentID, data: data)
        return
        #endif
        let wait = 0.8 - Date.now.timeIntervalSince(lastSent)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        lastSent = .now
        func attempt() async throws {
            let batch = db.batch()
            batch.setData(data, forDocument: ref)
            batch.setData(["lastAt": FieldValue.serverTimestamp(), "lastMsg": ref.documentID], forDocument: db.document("rate/\(me)"))
            try await batch.commit()
        }
        do { try await attempt() } catch {
            // A slow network can land two sends closer than the server's 600 ms limit: retry once.
            try? await Task.sleep(for: .seconds(1))
            lastSent = .now
            try await attempt()
        }
    }

    func send(text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, chat?.isActive == true else { return }
        let ref = db.collection("chats/\(chatId)/messages").document()
        var data: [String: Any] = ["from": me, "type": "text", "text": String(t.prefix(2000)), "at": stamp]
        if let reply = takeReply() { data["replyTo"] = reply }
        Task {
            do { try await commit(ref, data) }
            catch { self.error = "ما انرسلت الرسالة" }
        }
    }

    /// Uploads first, then writes the message pointing at the uploaded file.
    func send(media data: Data, type: String, contentType: String, ext: String, secret: Bool, durationMs: Int? = nil, size: CGSize? = nil) async {
        guard chat?.isActive == true, chat?.mediaUnlocked == true else { return }
        #if PREVIEW
        notice = "الصور والرسائل الصوتية تشتغل بعد ربط الخادم"
        return
        #endif
        uploading = true
        defer { uploading = false }
        let ref = db.collection("chats/\(chatId)/messages").document()
        let path = "chat/\(chatId)/\(ref.documentID)/file.\(ext)"
        let meta = StorageMetadata()
        meta.contentType = contentType
        meta.customMetadata = ["secret": secret ? "true" : "false", "uploader": me]
        do {
            _ = try await Storage.storage().reference(withPath: path).putDataAsync(data, metadata: meta)
            var media: [String: Any] = ["path": path, "secret": secret]
            if let durationMs { media["durationMs"] = durationMs }
            if let size { media["width"] = Int(size.width); media["height"] = Int(size.height) }
            var data: [String: Any] = ["from": me, "type": type, "media": media, "at": FieldValue.serverTimestamp()]
            if let reply = takeReply() { data["replyTo"] = reply }
            try await commit(ref, data)
        } catch {
            self.error = "ما انرفع الملف، جرّب مرة ثانية"
        }
    }

    func sendImage(_ image: UIImage, secret: Bool) async {
        let resized = image.resizedForUpload()
        guard let data = resized.jpegData(compressionQuality: 0.8) else { return }
        await send(media: data, type: "image", contentType: "image/jpeg", ext: "jpg", secret: secret, size: resized.size)
    }

    private func takeReply() -> [String: Any]? {
        defer { replyingTo = nil }
        guard let r = replyingTo, let id = r.id, !r.isDeleted else { return nil }
        return ["id": id, "from": r.from, "preview": String(r.quotePreview.prefix(120))]
    }

    /// Delete for everyone (own messages, within 24 hours).
    func canDelete(_ m: Message) -> Bool {
        m.from == me && !m.isDeleted && (m.at?.dateValue().timeIntervalSinceNow ?? -1e9) > -86_400
    }

    func delete(_ m: Message) async {
        guard let id = m.id else { return }
        do { try await API.call("deleteMessage", ["chatId": chatId, "messageId": id]) }
        catch { self.error = error.localizedDescription }
    }

    func senderName(_ uid: String) -> String { uid == me ? "أنت" : (peer?.displayName ?? "") }

    // MARK: Typing

    private var lastTyping = Date.distantPast
    func userIsTyping() {
        guard chat?.isActive == true, Date.now.timeIntervalSince(lastTyping) > 3 else { return }
        lastTyping = .now
        db.document("chats/\(chatId)").updateData(["typing.\(me)": stamp])
    }

    // MARK: Actions

    func skip() async { try? await API.call("endChat", ["chatId": chatId]) }

    func addFriend() async {
        do {
            let r = try await API.call("sendFriendRequest", ["chatId": chatId])
            requestSent = true
            notice = r["status"] as? String == "friends" ? "صرتوا أصدقاء 🎉" : "انرسل طلب الصداقة"
        } catch { self.error = error.localizedDescription }
    }

    func block() async {
        do { try await API.call("blockUser", ["chatId": chatId]); notice = "انحظر المستخدم" }
        catch { self.error = error.localizedDescription }
    }

    func report(_ reason: ReportReason, note: String, messageId: String? = nil) async {
        var data: [String: Any] = ["chatId": chatId, "reason": reason.rawValue, "note": note]
        if let messageId { data["messageId"] = messageId }
        do {
            try await API.call("reportUser", data)
            notice = "وصلنا بلاغك وانحظر المستخدم. شكراً لأنك تحمي المجتمع."
        } catch { self.error = error.localizedDescription }
    }

    func openSecret(_ m: Message) async -> UIImage? {
        guard let id = m.id else { return nil }
        do {
            let r = try await API.call("openSecretMedia", ["chatId": chatId, "messageId": id])
            guard let url = (r["url"] as? String).flatMap(URL.init(string:)) else { return nil }
            // Ephemeral session: the one-time photo is never written to a disk cache.
            let (data, _) = try await URLSession(configuration: .ephemeral).data(from: url)
            return UIImage(data: data)
        } catch { self.error = (error as? API.Failure)?.message ?? "تعذّر فتح الصورة"; return nil }
    }

    /// Media is fetched through the Storage SDK, so the security rules (member, moderated)
    /// are checked on every read; no permanent public links are ever created.
    func mediaData(_ path: String) async -> Data? {
        if let cached = MediaCache.shared.object(forKey: path as NSString) { return cached as Data }
        guard let data = try? await Storage.storage().reference(withPath: path).data(maxSize: 10 * 1024 * 1024) else { return nil }
        MediaCache.shared.setObject(data as NSData, forKey: path as NSString, cost: data.count)
        return data
    }
}

enum MediaCache {
    static let shared: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()
}

extension UIImage {
    /// Caps the long edge at 1600px to keep uploads small and strip camera EXIF/location data.
    func resizedForUpload(maxEdge: CGFloat = 1600) -> UIImage {
        let scale = min(1, maxEdge / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}
