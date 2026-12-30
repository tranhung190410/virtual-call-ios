import AVFoundation
import CallKit
import Combine
import Foundation

enum CallDirection: String, CaseIterable, Identifiable {
    case outgoing = "Gọi đi"
    case incoming = "Gọi đến"
    var id: String { rawValue }
}

final class CallManager: NSObject, ObservableObject {
    @Published var isCallActive = false
    @Published var statusText = "Sẵn sàng"
    @Published var elapsedSeconds = 0
    @Published var remainingSeconds: Int? = nil

    private let provider: CXProvider
    private let callController = CXCallController()

    private var activeCallUUID: UUID?
    private var connectedAt: Date?
    private var targetDuration: Int?
    private var pendingRingTask: DispatchWorkItem?
    private var tickTimer: DispatchSourceTimer?
    private var silentPlayer: AVAudioPlayer?

    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber, .generic]
        config.includesCallsInRecents = true

        self.provider = CXProvider(configuration: config)
        super.init()
        self.provider.setDelegate(self, queue: nil)
    }

    func startVirtualCall(
        phoneNumber: String,
        callerName: String,
        direction: CallDirection,
        autoEndSeconds: Int?,
        incomingDelaySeconds: Int
    ) {
        let cleaned = phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            updateUI { self.statusText = "Nhập số điện thoại trước." }
            return
        }
        guard activeCallUUID == nil else {
            updateUI { self.statusText = "Đang có cuộc gọi chạy." }
            return
        }

        let uuid = UUID()
        self.activeCallUUID = uuid
        self.targetDuration = (autoEndSeconds ?? 0) > 0 ? autoEndSeconds : nil
        self.connectedAt = nil

        let trimmedName = callerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String? = trimmedName.isEmpty ? nil : trimmedName

        switch direction {
        case .outgoing:
            startOutgoing(uuid: uuid, number: cleaned, displayName: displayName)
        case .incoming:
            scheduleIncoming(
                uuid: uuid,
                number: cleaned,
                displayName: displayName,
                delay: max(0, incomingDelaySeconds)
            )
        }
    }

    func endActiveCall() {
        pendingRingTask?.cancel()
        pendingRingTask = nil

        guard let uuid = activeCallUUID else {
            resetState(message: "Đã hủy")
            return
        }

        let endAction = CXEndCallAction(call: uuid)
        let tx = CXTransaction(action: endAction)
        callController.request(tx) { [weak self] error in
            if error != nil {
                self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
                self?.resetState(message: "Đã kết thúc cuộc gọi")
            }
        }
    }

    private func startOutgoing(uuid: UUID, number: String, displayName: String?) {
        let handle = CXHandle(type: .phoneNumber, value: number)
        let startAction = CXStartCallAction(call: uuid, handle: handle)
        startAction.isVideo = false
        if let name = displayName {
            startAction.contactIdentifier = name
        }

        updateUI {
            self.isCallActive = true
            self.statusText = "Đang kết nối..."
        }

        callController.request(CXTransaction(action: startAction)) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.resetState(message: "Lỗi CallKit: \(error.localizedDescription)")
                return
            }

            let update = CXCallUpdate()
            update.remoteHandle = handle
            update.localizedCallerName = displayName
            update.hasVideo = false
            update.supportsHolding = true
            update.supportsDTMF = true
            self.provider.reportCall(with: uuid, updated: update)
            self.provider.reportOutgoingCall(with: uuid, startedConnectingAt: Date())

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self, self.activeCallUUID == uuid else { return }
                let now = Date()
                self.connectedAt = now
                self.provider.reportOutgoingCall(with: uuid, connectedAt: now)
                self.startSilentAudio()
                self.startTickTimer(for: uuid)
                self.updateUI {
                    self.statusText = "Đang trong cuộc gọi (ảo)"
                }
            }
        }
    }

    private func scheduleIncoming(uuid: UUID, number: String, displayName: String?, delay: Int) {
        updateUI {
            self.isCallActive = true
            self.statusText = delay > 0 ? "Sẽ đổ chuông sau \(delay)s..." : "Đang đổ chuông..."
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.activeCallUUID == uuid else { return }
            let update = CXCallUpdate()
            update.remoteHandle = CXHandle(type: .phoneNumber, value: number)
            update.localizedCallerName = displayName
            update.hasVideo = false
            update.supportsHolding = true
            update.supportsDTMF = true

            self.provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                guard let self = self else { return }
                if let error = error {
                    self.resetState(message: "Lỗi CallKit: \(error.localizedDescription)")
                } else {
                    self.updateUI { self.statusText = "Đang đổ chuông — bấm Nghe trên iPhone" }
                }
            }
        }

        self.pendingRingTask = work
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func startTickTimer(for uuid: UUID) {
        stopTickTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self = self, self.activeCallUUID == uuid, let start = self.connectedAt else { return }
            let elapsed = Int(Date().timeIntervalSince(start))
            let target = self.targetDuration

            self.updateUI {
                self.elapsedSeconds = elapsed
                if let t = target {
                    self.remainingSeconds = max(0, t - elapsed)
                } else {
                    self.remainingSeconds = nil
                }
            }

            if let t = target, elapsed >= t {
                self.stopTickTimer()
                self.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
                self.resetState(message: "Đã tự động cúp — kiểm tra Recents")
            }
        }
        self.tickTimer = timer
        timer.resume()
    }

    private func stopTickTimer() {
        tickTimer?.cancel()
        tickTimer = nil
    }

    // Keep iOS background execution alive while locked using an in-memory silent WAV loop.
    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [])
            try session.setActive(true)
        } catch {
            // Best effort; CallKit will activate the audio session via delegate as well.
        }
    }

    private func startSilentAudio() {
        configureAudioSession()
        if silentPlayer?.isPlaying == true { return }
        let wav = Self.makeSilentWav(durationSeconds: 1, sampleRate: 8000)
        do {
            let player = try AVAudioPlayer(data: wav)
            player.numberOfLoops = -1
            player.volume = 0.0
            player.prepareToPlay()
            player.play()
            self.silentPlayer = player
        } catch {
            // Ignore if audio player cannot initialize in simulator.
        }
    }

    private func stopSilentAudio() {
        silentPlayer?.stop()
        silentPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func resetState(message: String) {
        pendingRingTask?.cancel()
        pendingRingTask = nil
        stopTickTimer()
        stopSilentAudio()
        activeCallUUID = nil
        connectedAt = nil
        targetDuration = nil
        updateUI {
            self.isCallActive = false
            self.elapsedSeconds = 0
            self.remainingSeconds = nil
            self.statusText = message
        }
    }

    private func updateUI(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private static func makeSilentWav(durationSeconds: Int, sampleRate: UInt32) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = byteRate * UInt32(durationSeconds)
        let chunkSize = 36 + dataSize

        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        data.append(withUnsafeBytes(of: chunkSize.littleEndian) { Data($0) })
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        data.append(withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: numChannels.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: sampleRate.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: byteRate.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: blockAlign.littleEndian) { Data($0) })
        data.append(withUnsafeBytes(of: bitsPerSample.littleEndian) { Data($0) })
        data.append("data".data(using: .ascii)!)
        data.append(withUnsafeBytes(of: dataSize.littleEndian) { Data($0) })
        data.append(Data(count: Int(dataSize)))
        return data
    }
}

extension CallManager: CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        resetState(message: "CallKit đã reset")
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        configureAudioSession()
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        configureAudioSession()
        connectedAt = Date()
        startSilentAudio()
        startTickTimer(for: action.callUUID)
        updateUI {
            self.statusText = "Đang trong cuộc gọi (ảo)"
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        action.fulfill()
        resetState(message: "Đã kết thúc — kiểm tra Recents")
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        startSilentAudio()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        stopSilentAudio()
    }
}
