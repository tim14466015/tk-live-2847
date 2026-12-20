import AVFoundation
import Foundation

/// VTuber 口部追蹤：咪高峰音量，講嘢開口、唔講合口。
/// 爸B 2026-12-20 決定淨係做口部，面部/陀螺儀/手部追蹤全部移除。
final class MotionCapture: NSObject, ObservableObject {
    @Published var voiceEnabled = false { didSet { updateVoice() } }

    /// renderer 每幀讀：而家講緊嘢定唔講。
    var mouthOpen = false

    private var recorder: AVAudioRecorder?
    private var voiceTimer: Timer?

    private func updateVoice() {
        if voiceEnabled {
            try? AVAudioSession.sharedInstance().setCategory(
                .playAndRecord, mode: .videoChat,
                options: [.mixWithOthers, .defaultToSpeaker])
            try? AVAudioSession.sharedInstance().setActive(true)
            let url = URL(fileURLWithPath: "/dev/null")
            recorder = try? AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: Int(kAudioFormatAppleLossless),
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
            recorder?.isMeteringEnabled = true
            recorder?.record()
            voiceTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                // -35dB 以上當講緊嘢；加少少遲滯，唔好喺門檻邊閃。
                let power = recorder.averagePower(forChannel: 0)
                self.mouthOpen = self.mouthOpen ? power > -40 : power > -35
            }
        } else {
            voiceTimer?.invalidate(); voiceTimer = nil
            recorder?.stop(); recorder = nil
            mouthOpen = false
        }
    }
}
