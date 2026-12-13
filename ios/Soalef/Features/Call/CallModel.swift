import SwiftUI
import AVFoundation
import FirebaseFirestore
import WebRTC

/// Friend-to-friend voice calls over WebRTC. Signaling rides on calls/{id} in Firestore,
/// media is peer-to-peer (DTLS-SRTP encrypted), relayed through TURN only when needed.
@MainActor @Observable
final class CallModel: NSObject {
    enum State: Equatable { case connecting, ringing, live, ended(String) }
    var state: State = .connecting {
        didSet {
            if case .ended(let reason) = state, oldValue != state { onEnded?(reason, endedRemotely) }
            if state == .live, oldValue != .live { onLive?() }
            if state == .ringing, oldValue != .ringing { onRinging?() }
        }
    }
    /// Hooks for CallManager (CallKit): called once each.
    var onEnded: ((String, Bool) -> Void)?
    var onLive: (() -> Void)?
    var onRinging: (() -> Void)?
    private var endedRemotely = false
    /// The Firestore id of this call once known.
    private(set) var callId: String?
    var muted = false { didSet { audioTrack?.isEnabled = !muted } }
    var speaker = false {
        didSet {
            let rtc = RTCAudioSession.sharedInstance()
            rtc.lockForConfiguration()
            try? rtc.overrideOutputAudioPort(speaker ? .speaker : .none)
            rtc.unlockForConfiguration()
        }
    }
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
            self.callId = callId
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
                try? await self.callRef?.updateData(["status": "missed", "endedAt": FieldValue.serverTimestamp()])
                self.endedRemotely = true
                self.hangUp(remote: true, reason: "ما رد")
            }
        } catch { state = .ended((error as? API.Failure)?.message ?? "تعذّر الاتصال") }
    }

    /// Incoming call: fetch ICE servers, apply the caller's offer and reply with an answer.
    func answer(callId: String) async {
        // Answered from the lock screen without microphone access: say why instead of failing silently.
        guard await AVAudioApplication.requestRecordPermission() else {
            Self.decline(callId: callId)
            state = .ended("فعّل المايك من الإعدادات حتى ترد")
            return
        }
        do {
            let ref = Firestore.firestore().document("calls/\(callId)")
            self.callId = callId
            callRef = ref
            let r = try await API.call("getIceServers", ["callId": callId])
            try setup(ice: r["iceServers"])
            // The VoIP push can arrive before the caller has written the offer: wait briefly for it.
            var offer: [String: String]?
            for _ in 0..<20 {
                let snap = try await ref.getDocument(source: .server)
                if let s = snap.data()?["status"] as? String, s != "ringing" { break }
                if let o = snap.data()?["offer"] as? [String: String] { offer = o; break }
                try await Task.sleep(for: .milliseconds(500))
            }
            guard let sdp = offer?["sdp"] else { throw API.Failure(message: "انتهت المكالمة") }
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

    static func decline(callId: String) {
        Firestore.firestore().document("calls/\(callId)").updateData(["status": "declined"])
    }

    private func setup(ice: Any?) throws {
        let config = RTCConfiguration()
        config.iceServers = Self.parseIce(ice)
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self) else { throw API.Failure(message: "تعذّر الاتصال") }
        self.pc = pc
        // CallKit activates the audio session; WebRTC only configures it (manual audio, see CallManager).
        let rtc = RTCAudioSession.sharedInstance()
        rtc.lockForConfiguration()
        try? rtc.setCategory(AVAudioSession.Category.playAndRecord, with: [.allowBluetooth, .allowBluetoothA2DP])
        try? rtc.setMode(AVAudioSession.Mode.voiceChat)
        rtc.unlockForConfiguration()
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
                self.endedRemotely = true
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
            case .failed: self.endedRemotely = true; self.hangUp(reason: "انقطع الاتصال")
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

