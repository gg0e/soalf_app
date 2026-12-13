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

    private let db = Firestore.firestore()
    private var listeners: [ListenerRegistration] = []

    init(chatId: String, me: String) {
        self.chatId = chatId
        self.me = me
    }

    func start() {
        guard listeners.isEmpty else { return }
        listeners.append(db.document("chats/\(chatId)").addSnapshotListener { [weak self] snap, _ in
            guard let self, let chat = try? snap?.data(as: Chat.self) else { return }
            let first = self.chat == nil
            self.chat = chat
            if first { self.loadPeer(chat.peer(of: self.me)) }
        })
        listeners.append(db.collection("chats/\(chatId)/messages").order(by: "at").limit(toLast: 200)
            .addSnapshotListener { [weak self] snap, _ in
                guard let self, let docs = snap?.documents else { return }
                self.messages = docs.compactMap { try? $0.data(as: Message.self) }
                self.markRead()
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
        guard (chat?.unread?[me] ?? 1) > 0, Date().timeIntervalSince(lastRead) > 2 else { return }
        lastRead = .now
        Task { try? await API.call("markRead", ["chatId": chatId]) }
    }

    // MARK: Sending

    func send(text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, chat?.isActive == true else { return }
        let ref = db.collection("chats/\(chatId)/messages").document()
        ref.setData(["from": me, "type": "text", "text": String(t.prefix(2000)), "at": FieldValue.serverTimestamp()]) { [weak self] err in
            if err != nil { Task { @MainActor in self?.error = "ما انرسلت الرسالة" } }
        }
    }

    /// Uploads first, then writes the message pointing at the uploaded file.
    func send(media data: Data, type: String, contentType: String, ext: String, secret: Bool, durationMs: Int? = nil, size: CGSize? = nil) async {
        guard chat?.isActive == true else { return }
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
            try await ref.setData(["from": me, "type": type, "media": media, "at": FieldValue.serverTimestamp()])
        } catch {
            self.error = "ما انرفع الملف، جرّب مرة ثانية"
        }
    }

    func sendImage(_ image: UIImage, secret: Bool) async {
        guard let data = image.resizedForUpload().jpegData(compressionQuality: 0.8) else { return }
        await send(media: data, type: "image", contentType: "image/jpeg", ext: "jpg", secret: secret, size: image.size)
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

    func report(_ reason: ReportReason, note: String) async {
        do {
            try await API.call("reportUser", ["chatId": chatId, "reason": reason.rawValue, "note": note])
            notice = "وصلنا بلاغك وانحظر المستخدم. شكراً لأنك تحمي المجتمع."
        } catch { self.error = error.localizedDescription }
    }

    func openSecret(_ m: Message) async -> URL? {
        guard let id = m.id else { return nil }
        do {
            let r = try await API.call("openSecretMedia", ["chatId": chatId, "messageId": id])
            return (r["url"] as? String).flatMap(URL.init(string:))
        } catch { self.error = error.localizedDescription; return nil }
    }

    func mediaURL(_ path: String) async -> URL? {
        try? await Storage.storage().reference(withPath: path).downloadURL()
    }
}

extension UIImage {
    /// Caps the long edge at 1600px to keep uploads small and strip camera EXIF/location data.
    func resizedForUpload(maxEdge: CGFloat = 1600) -> UIImage {
        let scale = min(1, maxEdge / max(size.width, size.height))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}
