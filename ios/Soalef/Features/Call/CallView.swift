import SwiftUI
import AVFoundation
import FirebaseFirestore
import WebRTC

/// Friend-to-friend voice calls over WebRTC. Signaling rides on calls/{id} in Firestore,
/// media is peer-to-peer (DTLS-SRTP encrypted), relayed through TURN only when needed.
@MainActor @Observable
final class CallModel: NSObject {
    enum State: Equatable { case connecting, ringing, live, ended(String) }
    var state: State = .connecting
    var muted = false { didSet { audioTrack?.isEnabled = !muted } }
    var speaker = false { didSet { try? AVAudioSession.sharedInstance().overrideOutputAudioPort(speaker ? .speaker : .none) } }
    var seconds = 0

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
    }()
    private var pc: RTCPeerConnection?
    private var audioTrack: RTCAudioTrack?
    private var callRef: DocumentReference?
    private var listeners: [ListenerRegistration] = []
    private var timer: Timer?
    private var ringTimeout: Task<Void, Never>?
    /// Remote ICE candidates that arrive before the remote description is set are held here.
    private var pendingCandidates: [RTCIceCandidate] = []
    private let me: String
    private let isCaller: Bool

    init(me: String, isCaller: Bool) { self.me = me; self.isCaller = isCaller }

    /// Outgoing call to a friend.
    func call(peer: String) async {
        guard await AVAudioApplication.requestRecordPermission() else { state = .ended("فعّل المايك حتى تتصل"); return }
        do {
            let r = try await API.call("startCall", ["uid": peer])
            guard let callId = r["callId"] as? String else { throw API.Failure(message: "تعذّر الاتصال") }
            callRef = Firestore.firestore().document("calls/\(callId)")
            try setup(ice: r["iceServers"])
            let offer = try await pc!.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
            try await pc!.setLocalDescription(offer)
            try await callRef!.updateData(["offer": ["type": "offer", "sdp": offer.sdp]])
            state = .ringing
            listen()
            ringTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(45))
                guard let self, !Task.isCancelled, self.state == .ringing else { return }
                self.callRef?.updateData(["status": "missed", "endedAt": FieldValue.serverTimestamp()])
                self.hangUp(remote: true, reason: "ما رد")
            }
        } catch { state = .ended((error as? API.Failure)?.message ?? "تعذّر الاتصال") }
    }

    /// Incoming call: fetch ICE servers, apply the caller's offer and reply with an answer.
    func answer(callId: String) async {
        guard await AVAudioApplication.requestRecordPermission() else { decline(callId: callId); return }
        do {
            let ref = Firestore.firestore().document("calls/\(callId)")
            callRef = ref
            let r = try await API.call("getIceServers", ["callId": callId])
            try setup(ice: r["iceServers"])
            let snap = try await ref.getDocument()
            guard let o = snap.data()?["offer"] as? [String: String], let sdp = o["sdp"] else { throw API.Failure(message: "انتهت المكالمة") }
            try await pc!.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: sdp))
            let answer = try await pc!.answer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
            try await pc!.setLocalDescription(answer)
            try await ref.updateData(["answer": ["type": "answer", "sdp": answer.sdp], "status": "accepted"])
            listen()
        } catch { state = .ended((error as? API.Failure)?.message ?? "تعذّر الاتصال") }
    }

    func decline(callId: String) {
        Firestore.firestore().document("calls/\(callId)").updateData(["status": "declined"])
        state = .ended("رفضت المكالمة")
    }

    private func setup(ice: Any?) throws {
        let config = RTCConfiguration()
        config.iceServers = Self.parseIce(ice)
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self) else { throw API.Failure(message: "تعذّر الاتصال") }
        self.pc = pc
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
        try session.setActive(true)
        let source = Self.factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        let track = Self.factory.audioTrack(with: source, trackId: "audio0")
        pc.add(track, streamIds: ["stream0"])
        audioTrack = track
    }

    private func listen() {
        guard let callRef else { return }
        listeners.append(callRef.addSnapshotListener { [weak self] snap, _ in
            guard let self, let d = snap?.data() else { return }
            if let status = d["status"] as? String, ["declined", "ended", "missed"].contains(status) {
                self.hangUp(remote: true, reason: status == "declined" ? "رفض المكالمة" : status == "missed" ? "ما رد" : "انتهت المكالمة")
                return
            }
            if self.isCaller, !self.answerApplied, let a = d["answer"] as? [String: String], let sdp = a["sdp"] {
                self.answerApplied = true
                self.ringTimeout?.cancel()
                Task {
                    try? await self.pc?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp))
                    self.flushCandidates()
                }
            }
        })
        listeners.append(callRef.collection("candidates").whereField("from", isNotEqualTo: me).addSnapshotListener { [weak self] snap, _ in
            snap?.documentChanges.filter { $0.type == .added }.forEach { ch in
                let d = ch.document.data()
                guard let c = d["candidate"] as? String else { return }
                let cand = RTCIceCandidate(sdp: c, sdpMLineIndex: Int32(d["sdpMLineIndex"] as? Int ?? 0), sdpMid: d["sdpMid"] as? String)
                self?.addRemote(cand)
            }
        })
    }

    private var answerApplied = false
    private var candidateCount = 0

    private func addRemote(_ candidate: RTCIceCandidate) {
        guard let pc, pc.remoteDescription != nil else { pendingCandidates.append(candidate); return }
        Task { try? await pc.add(candidate) }
    }

    private func flushCandidates() {
        let list = pendingCandidates; pendingCandidates.removeAll()
        list.forEach(addRemote)
    }

    func hangUp(remote: Bool = false, reason: String = "انتهت المكالمة") {
        if case .ended = state { return }
        if !remote { callRef?.updateData(["status": "ended", "endedAt": FieldValue.serverTimestamp()]) }
        listeners.forEach { $0.remove() }; listeners.removeAll()
        timer?.invalidate()
        ringTimeout?.cancel()
        pc?.close(); pc = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .ended(reason)
    }

    private func becameLive() {
        guard state != .live else { return }
        state = .live
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.seconds += 1 } }
    }

    private static func parseIce(_ raw: Any?) -> [RTCIceServer] {
        let list: [[String: Any]] = (raw as? [[String: Any]]) ?? ((raw as? [String: Any]).map { [$0] } ?? [])
        let servers = list.compactMap { s -> RTCIceServer? in
            let urls = (s["urls"] as? [String]) ?? ((s["urls"] as? String).map { [$0] } ?? [])
            guard !urls.isEmpty else { return nil }
            return RTCIceServer(urlStrings: urls, username: s["username"] as? String, credential: s["credential"] as? String)
        }
        return servers.isEmpty ? [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])] : servers
    }
}

extension CallModel: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        Task { @MainActor in
            // Ids are "<uid>_<n>": the rules allow at most 100 per person per call.
            guard self.candidateCount < 100 else { return }
            let id = "\(self.me)_\(self.candidateCount)"
            self.candidateCount += 1
            try? await self.callRef?.collection("candidates").document(id).setData([
                "from": self.me, "candidate": candidate.sdp, "sdpMid": candidate.sdpMid ?? "", "sdpMLineIndex": Int(candidate.sdpMLineIndex),
            ])
        }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in
            switch newState {
            case .connected, .completed: self.becameLive()
            case .failed: self.hangUp(reason: "انقطع الاتصال")
            default: break
            }
        }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

struct CallView: View {
    let peer: String
    let profile: Profile?
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var model: CallModel?

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            MaskAvatar(seed: profile?.avatar ?? 0, size: 120)
            Text(profile?.displayName ?? "").font(.app(.title, .bold))
            Text(statusText).font(.app(.body)).foregroundStyle(Palette.secondary).monospacedDigit()
            Spacer()
            HStack(spacing: 28) {
                control(model?.muted == true ? "mic.slash.fill" : "mic.fill", "كتم", on: model?.muted == true) { model?.muted.toggle() }
                Button { model?.hangUp() } label: {
                    Image(systemName: "phone.down.fill").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 76, height: 76).background(Palette.danger, in: Circle())
                }
                .accessibilityLabel("إنهاء المكالمة")
                control("speaker.wave.2.fill", "السماعة", on: model?.speaker == true) { model?.speaker.toggle() }
            }
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.ignoresSafeArea())
        .task {
            guard model == nil, let me = session.uid else { return }
            let m = CallModel(me: me, isCaller: true)
            model = m
            await m.call(peer: peer)
        }
        .onChange(of: model?.state) { _, s in
            if case .ended = s { Task { try? await Task.sleep(for: .seconds(1.2)); dismiss() } }
        }
    }

    private var statusText: String {
        switch model?.state {
        case .live: Duration.seconds(model?.seconds ?? 0).formatted(.time(pattern: .minuteSecond))
        case .ringing: "يرن…"
        case .ended(let r): r
        default: "جارٍ الاتصال…"
        }
    }

    private func control(_ icon: String, _ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 22, weight: .semibold))
                .foregroundStyle(on ? Palette.onAccent : Palette.text)
                .frame(width: 64, height: 64).background(on ? Palette.orange : Palette.surface, in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// Watches for calls ringing for me while the app is open. A ring stays on screen until
/// its own view closes, so answering (status → accepted) never tears the call down.
@MainActor @Observable
final class IncomingCalls {
    struct Ring: Identifiable { let id: String; let caller: String }
    var ring: Ring? { didSet { if ring == nil { pickNext() } } }
    private var listener: ListenerRegistration?
    private var uid = ""
    private var latest: [QueryDocumentSnapshot] = []
    private var handled: Set<String> = []
    func start(uid: String) {
        guard listener == nil else { return }
        listener = Firestore.firestore().collection("calls")
            .whereField("members", arrayContains: uid).whereField("status", isEqualTo: "ringing")
            .addSnapshotListener { [weak self] snap, _ in
                guard let self else { return }
                self.latest = snap?.documents ?? []
                self.pickNext()
            }
        self.uid = uid
    }

    /// Shows the next fresh ringing call, also after the previous one was closed.
    private func pickNext() {
        guard ring == nil else { return }
        let fresh = Date.now.addingTimeInterval(-45)
        let doc = latest.first {
            !handled.contains($0.documentID) && ($0.data()["callee"] as? String) == uid
                && (($0.data()["at"] as? Timestamp)?.dateValue() ?? .distantPast) > fresh
        }
        if let doc {
            handled.insert(doc.documentID)
            ring = Ring(id: doc.documentID, caller: doc.data()["caller"] as? String ?? "")
        }
    }
}

struct IncomingCallView: View {
    let ring: IncomingCalls.Ring
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var profile: Profile?
    @State private var model: CallModel?

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            MaskAvatar(seed: profile?.avatar ?? 0, size: 120)
            Text(profile?.displayName ?? "").font(.app(.title, .bold))
            Text(status).font(.app(.body)).foregroundStyle(Palette.secondary).monospacedDigit()
            Spacer()
            if model == nil {
                HStack(spacing: 60) {
                    round("phone.down.fill", Palette.danger, "رفض") { CallModel(me: session.uid ?? "", isCaller: false).decline(callId: ring.id); dismiss() }
                    round("phone.fill", Palette.success, "رد") {
                        let m = CallModel(me: session.uid ?? "", isCaller: false); model = m
                        Task { await m.answer(callId: ring.id) }
                    }
                }
            } else {
                round("phone.down.fill", Palette.danger, "إنهاء المكالمة") { model?.hangUp() }
            }
        }
        .padding(.bottom, 40).frame(maxWidth: .infinity)
        .background(Palette.background.ignoresSafeArea())
        .task { profile = try? await Firestore.firestore().document("profiles/\(ring.caller)").getDocument().data(as: Profile.self) }
        .task {
            // Caller hung up (or the ring timed out) before we answered.
            for await status in CallStatusStream(callId: ring.id).values {
                if model == nil, ["ended", "missed", "declined"].contains(status) { dismiss(); return }
            }
        }
        .onChange(of: model?.state) { _, s in if case .ended = s { Task { try? await Task.sleep(for: .seconds(1)); dismiss() } } }
        .sensoryFeedback(.impact(weight: .heavy), trigger: model == nil)
    }

    private var status: String {
        switch model?.state {
        case nil: "مكالمة واردة"
        case .live: Duration.seconds(model?.seconds ?? 0).formatted(.time(pattern: .minuteSecond))
        case .ended(let r): r
        default: "جارٍ الاتصال…"
        }
    }

    private func round(_ icon: String, _ color: Color, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                .frame(width: 76, height: 76).background(color, in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// Status updates of one call document as an async sequence.
struct CallStatusStream {
    let callId: String
    var values: AsyncStream<String> {
        AsyncStream { cont in
            let l = Firestore.firestore().document("calls/\(callId)").addSnapshotListener { snap, _ in
                if let s = snap?.data()?["status"] as? String { cont.yield(s) } else if snap?.exists == false { cont.yield("ended") }
            }
            cont.onTermination = { _ in l.remove() }
        }
    }
}
