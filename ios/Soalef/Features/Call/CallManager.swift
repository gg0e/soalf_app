import SwiftUI
import CallKit
import PushKit
import AVFoundation
import FirebaseAuth
import FirebaseFirestore
import WebRTC

/// Rings calls through the system phone UI (CallKit), also when the app is closed or the
/// phone is locked. A VoIP push (PushKit) wakes the app; while it is open, a Firestore
/// listener reports the same call, deduplicated by call id.
@MainActor @Observable
final class CallManager: NSObject {
    static let shared = CallManager()

    struct Active {
        let uuid: UUID
        var callId: String?
        let peer: String
        let name: String
        let outgoing: Bool
        var model: CallModel?
    }

    /// The call on screen in the app (outgoing, or incoming after answering).
    private(set) var active: Active?
    var showScreen: Bool { active?.model != nil }
    private(set) var voipToken: String?

    private let provider: CXProvider
    private let controller = CXCallController()
    private var registry: PKPushRegistry?
    private var reported: Set<String> = []
    /// Calls seen by the listener whose caller profile is still loading.
    private var pending: Set<String> = []
    private var endedLocally: Set<UUID> = []
    private var statusListener: ListenerRegistration?
    private var ringListener: ListenerRegistration?
    private var ringUid: String?

    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        config.includesCallsInRecents = false   // anonymous app: keep calls out of the phone's history
        config.iconTemplateImageData = UIImage(named: "CallKitIcon")?.pngData()
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: nil)
        // WebRTC must not touch the audio session until CallKit activates it.
        RTCAudioSession.sharedInstance().useManualAudio = true
        RTCAudioSession.sharedInstance().isAudioEnabled = false
    }

    /// Call once at launch: PushKit must be registered before a VoIP push can be delivered.
    func startPushKit() {
        guard registry == nil else { return }
        let r = PKPushRegistry(queue: .main)
        r.delegate = self
        r.desiredPushTypes = [.voIP]
        registry = r
    }

    func registerVoipToken() {
        guard let voipToken, Auth.auth().currentUser != nil else { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        Task { try? await API.call("registerVoipToken", ["token": voipToken, "sandbox": sandbox]) }
    }

    // MARK: Ringing while the app is open

    func watchRings(uid: String) {
        guard ringUid != uid else { return }
        ringListener?.remove()
        ringUid = uid
        ringListener = Firestore.firestore().collection("calls")
            .whereField("members", arrayContains: uid).whereField("status", isEqualTo: "ringing")
            .addSnapshotListener { [weak self] snap, _ in
                guard let self else { return }
                let fresh = Date.now.addingTimeInterval(-45)
                for d in snap?.documents ?? [] {
                    let x = d.data()
                    guard (x["callee"] as? String) == uid, x["offer"] != nil,
                          ((x["at"] as? Timestamp)?.dateValue() ?? .distantPast) > fresh else { continue }
                    let caller = x["caller"] as? String ?? ""
                    guard !self.reported.contains(d.documentID), !self.pending.contains(d.documentID) else { continue }
                    self.pending.insert(d.documentID)
                    Task {
                        defer { self.pending.remove(d.documentID) }
                        let p = try? await Firestore.firestore().document("profiles/\(caller)").getDocument().data(as: Profile.self)
                        self.reportIncoming(callId: d.documentID, caller: caller, name: p?.displayName ?? "سوالف")
                    }
                }
            }
    }

    func stopWatching() { ringListener?.remove(); ringListener = nil; ringUid = nil }

    // MARK: Incoming

    /// Every VoIP push must end in reportNewIncomingCall, or iOS stops delivering them.
    func reportIncoming(callId: String, caller: String, name: String, completion: (() -> Void)? = nil) {
        // From the in-app listener (no completion) a known call is simply skipped. A VoIP push must
        // always be reported, so a duplicate push is reported and ended at once below.
        if completion == nil, reported.contains(callId) || active != nil { return }
        let uuid = UUID()
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: caller)
        update.localizedCallerName = name
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        let duplicate = reported.contains(callId)
        let busy = active != nil
        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            Task { @MainActor in
                defer { completion?() }
                guard let self else { return }
                if error != nil { return }
                if duplicate || busy {
                    // Already ringing (push + listener) or on another call: end the extra one at once.
                    self.provider.reportCall(with: uuid, endedAt: nil, reason: duplicate ? .answeredElsewhere : .unanswered)
                    if busy && !duplicate { CallModel.decline(callId: callId) }
                    return
                }
                self.active = Active(uuid: uuid, callId: callId, peer: caller, name: name, outgoing: false)
                self.watchStatus(callId: callId, uuid: uuid)
            }
        }
        reported.insert(callId)
    }

    /// The caller hung up or the ring timed out before we answered.
    private func watchStatus(callId: String, uuid: UUID) {
        statusListener?.remove()
        statusListener = Firestore.firestore().document("calls/\(callId)").addSnapshotListener { [weak self] snap, _ in
            guard let self, self.active?.uuid == uuid, self.active?.model == nil else { return }
            let status = snap?.data()?["status"] as? String ?? (snap?.exists == false ? "ended" : "ringing")
            switch status {
            case "ended", "declined": self.finish(uuid, reason: .remoteEnded)
            case "missed": self.finish(uuid, reason: .unanswered)
            case "accepted": self.finish(uuid, reason: .answeredElsewhere)
            default: break
            }
        }
    }

    // MARK: Outgoing

    func startCall(peer: String, name: String) {
        guard active == nil, let me = Auth.auth().currentUser?.uid else { return }
        let uuid = UUID()
        let model = CallModel(me: me, isCaller: true)
        hook(model, uuid: uuid)
        active = Active(uuid: uuid, callId: nil, peer: peer, name: name, outgoing: true, model: model)
        let handle = CXHandle(type: .generic, value: peer)
        let action = CXStartCallAction(call: uuid, handle: handle)
        action.contactIdentifier = name
        controller.request(CXTransaction(action: action)) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in self?.active?.model?.state = .ended("تعذّر الاتصال"); self?.clear(uuid) }
        }
    }

    // MARK: Controls from the call screen

    func hangUp() {
        guard let uuid = active?.uuid else { return }
        controller.request(CXTransaction(action: CXEndCallAction(call: uuid))) { _ in }
    }

    func setMuted(_ muted: Bool) {
        guard let uuid = active?.uuid else { return }
        controller.request(CXTransaction(action: CXSetMutedCallAction(call: uuid, muted: muted))) { _ in }
    }

    func endAll() { hangUp(); stopWatching() }

    // MARK: Helpers

    private func hook(_ model: CallModel, uuid: UUID) {
        model.onRinging = { [weak self] in
            guard let self else { return }
            self.active?.callId = model.callId
            if let id = model.callId { self.reported.insert(id) }
            self.provider.reportOutgoingCall(with: uuid, startedConnectingAt: .now)
        }
        model.onLive = { [weak self] in
            guard let self, self.active?.outgoing == true else { return }
            self.provider.reportOutgoingCall(with: uuid, connectedAt: .now)
        }
        model.onEnded = { [weak self] _, remote in
            guard let self else { return }
            if !self.endedLocally.contains(uuid) {
                self.provider.reportCall(with: uuid, endedAt: .now, reason: remote ? .remoteEnded : .failed)
            }
            // Leave the final status on screen for a moment.
            Task { try? await Task.sleep(for: .seconds(1.2)); self.clear(uuid) }
        }
    }

    private func finish(_ uuid: UUID, reason: CXCallEndedReason) {
        provider.reportCall(with: uuid, endedAt: .now, reason: reason)
        clear(uuid)
    }

    private func clear(_ uuid: UUID) {
        guard active?.uuid == uuid else { return }
        statusListener?.remove(); statusListener = nil
        active = nil
        endedLocally.remove(uuid)
    }
}

extension CallManager: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor in
            self.active?.model?.hangUp()
            if let uuid = self.active?.uuid { self.clear(uuid) }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor in
            guard let a = self.active, a.uuid == action.callUUID, let model = a.model else { action.fail(); return }
            action.fulfill()
            await model.call(peer: a.peer)
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor in
            guard var a = self.active, a.uuid == action.callUUID, let callId = a.callId,
                  let me = Auth.auth().currentUser?.uid else { action.fail(); return }
            let model = CallModel(me: me, isCaller: false)
            self.hook(model, uuid: a.uuid)
            a.model = model
            self.active = a
            self.statusListener?.remove(); self.statusListener = nil
            action.fulfill()
            await model.answer(callId: callId)
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor in
            guard let a = self.active, a.uuid == action.callUUID else { action.fulfill(); return }
            self.endedLocally.insert(a.uuid)
            if let model = a.model {
                model.hangUp()
            } else if let callId = a.callId {
                CallModel.decline(callId: callId)   // declined from the lock screen / banner
                self.clear(a.uuid)
            }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor in
            self.active?.model?.muted = action.isMuted
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fail()
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        let rtc = RTCAudioSession.sharedInstance()
        rtc.audioSessionDidActivate(audioSession)
        rtc.isAudioEnabled = true
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        let rtc = RTCAudioSession.sharedInstance()
        rtc.isAudioEnabled = false
        rtc.audioSessionDidDeactivate(audioSession)
    }
}

extension CallManager: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            self.voipToken = token
            self.registerVoipToken()
        }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        Task { @MainActor in self.voipToken = nil }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                                  for type: PKPushType, completion: @escaping () -> Void) {
        let d = payload.dictionaryPayload
        let callId = d["callId"] as? String ?? UUID().uuidString
        let caller = d["caller"] as? String ?? ""
        let name = d["callerName"] as? String ?? "سوالف"
        // Delivered on the main queue (registry queue), so report synchronously.
        MainActor.assumeIsolated {
            self.reportIncoming(callId: callId, caller: caller, name: name, completion: completion)
        }
    }
}
