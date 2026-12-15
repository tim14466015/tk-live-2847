import CoreMedia
import HaishinKit
import ReplayKit
import RTMPHaishinKit
import VideoToolbox

/// ReplayKit Broadcast Upload Extension：螢幕畫面 + App 聲／咪高峰混音，
/// 以 RTMPS 推去 YouTube。音軌 0 = 咪高峰，音軌 1 = App 聲音。
final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    private var settings = LiveSettings()
    private var mixer: MediaMixer?
    private var connection: RTMPConnection?
    private var stream: RTMPStream?
    private var isPaused = false
    private var reconnectAttempts = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        settings = SharedStore.load()
        guard let pending = SharedStore.loadPending() else {
            finishBroadcastWithError(NSError(
                domain: "TianRanLive", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "未準備直播，請先返「天然直播」㩒「準備直播」。"]))
            return
        }
        SharedStore.saveStatus(BroadcastStatus(state: "live", message: nil, updatedAt: Date()))
        Task { await startStreaming(pending: pending) }
    }

    private func startStreaming(pending: PendingStream) async {
        let mixer = MediaMixer(captureSessionMode: .manual, multiTrackAudioMixingEnabled: true)
        let connection = RTMPConnection()
        let stream = RTMPStream(connection: connection)
        self.mixer = mixer
        self.connection = connection
        self.stream = stream

        var videoMixerSettings = await mixer.videoMixerSettings
        videoMixerSettings.mode = .passthrough
        await mixer.setVideoMixerSettings(videoMixerSettings)

        var audioMixerSettings = AudioMixerSettings(sampleRate: 44100, channels: 2, mainTrack: 0)
        audioMixerSettings.tracks[0] = AudioMixerTrackSettings(
            volume: Float(settings.microphoneVolume),
            isMuted: settings.audioMode == .appOnly)
        audioMixerSettings.tracks[1] = AudioMixerTrackSettings(
            volume: Float(settings.appAudioVolume),
            isMuted: settings.audioMode == .microphoneOnly)
        await mixer.setAudioMixerSettings(audioMixerSettings)

        var videoSettings = await stream.videoSettings
        videoSettings.videoSize = settings.orientation == .portrait
            ? CGSize(width: 720, height: 1280)
            : CGSize(width: 1280, height: 720)
        videoSettings.bitRate = settings.videoBitrateMbps * 1_000_000
        videoSettings.profileLevel = kVTProfileLevel_H264_Main_AutoLevel as String
        videoSettings.maxKeyFrameIntervalDuration = 2
        videoSettings.scalingMode = .letterbox
        videoSettings.bitRateMode = .constant
        try? await stream.setVideoSettings(videoSettings)

        var audioSettings = await stream.audioSettings
        audioSettings.bitRate = 128 * 1000
        // sampleRate 係 HaishinKit 嘅 let 常數，唔可以改；mixer 已設 44100。
        try? await stream.setAudioSettings(audioSettings)

        await stream.setVideoInputBufferCounts(5)
        await mixer.addOutput(stream)
        await mixer.startRunning()

        do {
            _ = try await connection.connect(pending.ingestURL)
            _ = try await stream.publish(pending.streamName)
            reconnectAttempts = 0
        } catch {
            await reconnect(pending: pending)
        }
    }

    /// 斷線基本重連：最多 3 次；再失敗就結束廣播並顯示錯誤。
    private func reconnect(pending: PendingStream) async {
        reconnectAttempts += 1
        guard reconnectAttempts <= 3, !isPaused else {
            SharedStore.saveStatus(BroadcastStatus(
                state: "error", message: "推流連線失敗，請檢查網絡後再試。", updatedAt: Date()))
            finishBroadcastWithError(NSError(
                domain: "TianRanLive", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "推流連線失敗，請檢查網絡後再試。"]))
            return
        }
        try? await Task.sleep(nanoseconds: UInt64(reconnectAttempts) * 2_000_000_000)
        guard let connection, let stream else { return }
        do {
            _ = try await connection.connect(pending.ingestURL)
            _ = try await stream.publish(pending.streamName)
            reconnectAttempts = 0
        } catch {
            await reconnect(pending: pending)
        }
    }

    override func broadcastPaused() {
        isPaused = true
        SharedStore.saveStatus(BroadcastStatus(state: "paused", message: nil, updatedAt: Date()))
        Task { await mixer?.stopRunning() }
    }

    override func broadcastResumed() {
        isPaused = false
        SharedStore.saveStatus(BroadcastStatus(state: "live", message: nil, updatedAt: Date()))
        Task { await mixer?.startRunning() }
    }

    override func broadcastFinished() {
        SharedStore.clearPending()
        SharedStore.saveStatus(BroadcastStatus(state: "finished", message: nil, updatedAt: Date()))
        let mixer = self.mixer
        let stream = self.stream
        let connection = self.connection
        Task {
            await mixer?.stopRunning()
            _ = try? await stream?.close()
            try? await connection?.close()
        }
        self.mixer = nil
        self.stream = nil
        self.connection = nil
    }

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        guard !isPaused, let mixer else { return }
        switch sampleBufferType {
        case .video:
            Task { await mixer.append(sampleBuffer) }
        case .audioMic:
            guard settings.audioMode != .appOnly else { return }
            Task { await mixer.append(sampleBuffer, track: 0) }
        case .audioApp:
            guard settings.audioMode != .microphoneOnly else { return }
            Task { await mixer.append(sampleBuffer, track: 1) }
        @unknown default:
            break
        }
    }
}
