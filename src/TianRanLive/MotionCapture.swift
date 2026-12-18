import ARKit
import AVFoundation
import CoreMotion
import Foundation
import Vision

/// VTuber 動作捕捉三開關，用戶自由選擇開邊個：
/// 1. 面部捕捉：ARKit 追蹤擰頭同張嘴（要前置鏡頭對住面）
/// 2. 聲音捕捉：咪高峰音量，講嘢先開口（揸車最實用）
/// 3. 轉彎感應：陀螺儀，轉彎時角色同軚盤跟住傾
final class MotionCapture: NSObject, ObservableObject {
    @Published var faceEnabled = false { didSet { updateFace() } }
    @Published var voiceEnabled = false { didSet { updateVoice() } }
    @Published var gyroEnabled = false { didSet { updateGyro() } }
    @Published var handEnabled = false

    // 捕捉結果，renderer 每幀讀
    var mouthOpen = false
    var headSway: CGFloat = 0   // -1...1
    var headBob: CGFloat = 0
    var tilt: CGFloat = 0       // 轉彎傾斜 -1...1
    var headYaw: CGFloat = 0    // 擰頭左右（弧度）
    var headPitch: CGFloat = 0  // 點頭上下
    var headRoll: CGFloat = 0   // 側頭
    var handX: CGFloat = 0.5    // 手腕位置 0...1
    var handY: CGFloat = 0.5
    var handSeen = false
    private var lastHandCheck = Date.distantPast

    private var arSession: ARSession?
    private var recorder: AVAudioRecorder?
    private var voiceTimer: Timer?
    private let motionManager = CMMotionManager()

    private func updateFace() {
        if faceEnabled {
            guard ARFaceTrackingConfiguration.isSupported else { return }
            let session = ARSession()
            session.delegate = self
            // 回調放背景 queue，唔好塞主線程令畫面定格。
            session.delegateQueue = DispatchQueue(label: "liveking.face")
            arSession = session
            let config = ARFaceTrackingConfiguration()
            config.isLightEstimationEnabled = false
            session.run(config, options: [.resetTracking, .removeExistingAnchors])
        } else {
            arSession?.pause()
            arSession = nil
            headSway = 0; headBob = 0
        }
    }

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
                // -30dB 以上當講緊嘢
                self.mouthOpen = recorder.averagePower(forChannel: 0) > -35
            }
        } else {
            voiceTimer?.invalidate(); voiceTimer = nil
            recorder?.stop(); recorder = nil
            mouthOpen = false
        }
    }

    private func updateGyro() {
        if gyroEnabled, motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
            motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let motion else { return }
                self?.tilt = CGFloat(max(-1, min(1, motion.attitude.roll)))
            }
        } else {
            motionManager.stopDeviceMotionUpdates()
            tilt = 0
        }
    }
}

extension MotionCapture: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard handEnabled, Date().timeIntervalSince(lastHandCheck) > 0.12 else { return }
        lastHandCheck = Date()
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.capturedImage, orientation: .leftMirrored)
        try? handler.perform([request])
        guard let observation = request.results?.first,
              let wrist = try? observation.recognizedPoint(.wrist),
              wrist.confidence > 0.3 else { handSeen = false; return }
        handSeen = true
        handX += (CGFloat(wrist.location.x) - handX) * 0.4
        handY += (CGFloat(wrist.location.y) - handY) * 0.4
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        guard let face = anchors.compactMap({ $0 as? ARFaceAnchor }).first else { return }
        if let jaw = face.blendShapes[.jawOpen]?.floatValue {
            mouthOpen = jaw > 0.12
        }
        let transform = face.transform
        headSway = CGFloat(max(-1, min(1, transform.columns.3.x * 10)))
        headBob = CGFloat(max(-1, min(1, transform.columns.3.y * 10)))
        // 擰頭主要訊號喺旋轉矩陣，唔係位置。
        headYaw = CGFloat(atan2(-transform.columns.2.x, transform.columns.2.z))
        headPitch = CGFloat(atan2(transform.columns.2.y, transform.columns.2.z))
        headRoll = CGFloat(atan2(transform.columns.1.x, transform.columns.1.y))
    }
}
