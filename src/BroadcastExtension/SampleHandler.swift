import CoreMedia
import ReplayKit

final class SampleHandler: RPBroadcastSampleHandler {
    private var settings = LiveSettings()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        settings = SharedStore.load()
        // TODO: 從共享 Keychain 讀取 YouTube 串流金鑰，建立 RTMPS 連線。
        // TODO: 按 settings 初始化 H.264／AAC 編碼器。
    }

    override func broadcastPaused() {
        // TODO: 暫停推流並通知主 App 更新狀態。
    }

    override func broadcastResumed() {
        // TODO: 恢復推流。
    }

    override func broadcastFinished() {
        // TODO: 關閉 RTMPS 連線同編碼器。
    }

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        switch sampleBufferType {
        case .video:
            // TODO: 縮放至 720×1280（直式）或 1280×720（橫式）後編碼推流。
            break
        case .audioApp:
            guard settings.audioMode != .microphoneOnly else { return }
            // TODO: 按 appAudioVolume 調整音量後混音。
            break
        case .audioMic:
            guard settings.audioMode != .appOnly else { return }
            // TODO: 按 microphoneVolume 調整音量後混音。
            break
        @unknown default:
            break
        }
    }
}
