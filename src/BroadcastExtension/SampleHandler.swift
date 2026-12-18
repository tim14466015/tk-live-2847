import CoreImage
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
    private var muteState = MuteState()
    private var lastMuteCheck = Date.distantPast
    private let muteLock = NSLock()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        settings = SharedStore.load()
        muteState = SharedStore.loadMuteState()
        guard let pending = SharedStore.loadPending() else {
            finishBroadcastWithError(NSError(
                domain: "TianRanLive", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "未準備直播，請先返「Live King」㩒「準備直播」。"]))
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

        await mixer.setAudioMixerSettings(makeAudioMixerSettings(muteState: muteState))

        var videoSettings = await stream.videoSettings
        let is1080 = settings.videoQuality == .fullHD1080
        videoSettings.videoSize = settings.orientation != .landscape
            ? (is1080 ? CGSize(width: 1080, height: 1920)
                      : CGSize(width: 720, height: 1280))
            : (is1080 ? CGSize(width: 1920, height: 1080)
                      : CGSize(width: 1280, height: 720))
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

    /// 音軌 0 = 咪高峰，音軌 1 = App 聲音。收音模式同快速靜音任一成立就靜音，
    /// 音量保留用戶設定。用 mixer 靜音而唔係掉棄 sample，靜音期間仍有音訊幀送出。
    private func makeAudioMixerSettings(muteState: MuteState) -> AudioMixerSettings {
        var audioMixerSettings = AudioMixerSettings(sampleRate: 44100, channels: 2, mainTrack: 0)
        audioMixerSettings.tracks[0] = AudioMixerTrackSettings(
            volume: Float(settings.microphoneVolume),
            isMuted: settings.audioMode == .appOnly || muteState.microphoneMuted)
        audioMixerSettings.tracks[1] = AudioMixerTrackSettings(
            volume: Float(settings.appAudioVolume),
            isMuted: settings.audioMode == .microphoneOnly || muteState.appAudioMuted)
        return audioMixerSettings
    }

    /// 直播中每約 0.4 秒檢查共享靜音狀態，有變即套用到 mixer，唔使停直播。
    private func pollMuteState(mixer: MediaMixer) {
        let now = Date()
        muteLock.lock()
        guard now.timeIntervalSince(lastMuteCheck) >= 0.4 else {
            muteLock.unlock()
            return
        }
        lastMuteCheck = now
        let newState = SharedStore.loadMuteState()
        guard newState != muteState else {
            muteLock.unlock()
            return
        }
        muteState = newState
        muteLock.unlock()
        let audioMixerSettings = makeAudioMixerSettings(muteState: newState)
        Task { await mixer.setAudioMixerSettings(audioMixerSettings) }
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

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// ReplayKit 畫面 buffer 永遠係直式尺寸，橫式靠 orientation 標記。
    /// passthrough 唔理標記，直播就會變窄直畫面；呢度按標記真旋轉像素。
    private func rotatedIfNeeded(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer {
        guard settings.orientation != .system,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else { return sampleBuffer }
        let bufferIsPortrait = CVPixelBufferGetHeight(pixelBuffer) > CVPixelBufferGetWidth(pixelBuffer)
        let wantLandscape = settings.orientation == .landscape
        guard bufferIsPortrait == wantLandscape else { return sampleBuffer }
        let orientationValue = (CMGetAttachment(
            sampleBuffer, key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil) as? NSNumber)?.uint32Value ?? 6
        let orientation = CGImagePropertyOrientation(rawValue: orientationValue) ?? .right
        let image = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        let width = Int(image.extent.width), height = Int(image.extent.height)
        var output: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA, attrs as CFDictionary,
                                  &output) == kCVReturnSuccess, let output
        else { return sampleBuffer }
        ciContext.render(image, to: output)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: output,
            formatDescriptionOut: &format)
        guard let format else { return sampleBuffer }
        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            decodeTimeStamp: .invalid)
        var rotated: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: output,
            formatDescription: format, sampleTiming: &timing,
            sampleBufferOut: &rotated)
        return rotated ?? sampleBuffer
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
        // 下一場直播由開聲開始，唔好帶住今場嘅靜音狀態。
        SharedStore.saveMuteState(MuteState())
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
        pollMuteState(mixer: mixer)
        switch sampleBufferType {
        case .video:
            let buffer = rotatedIfNeeded(sampleBuffer)
            Task { await mixer.append(buffer) }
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
