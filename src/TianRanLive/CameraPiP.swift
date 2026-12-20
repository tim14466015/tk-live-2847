import AVFoundation
import AVKit
import SwiftUI

/// 前／後鏡頭畫中畫小窗（可喺 App 內切換，直播同 PiP 唔使停）。
/// 主 App 用 AVCaptureSession 攞鏡頭畫面，餵入 AVSampleBufferDisplayLayer，
/// 再用 AVPictureInPictureController 變成系統浮動小窗（可拖動、捏放縮放）。
/// ReplayKit 廣播擷取成個畫面合成，包括 PiP 小窗，所以鏡頭會入直播畫面。
/// iOS 18+ 只需 voip 背景模式 + isMultitaskingCameraAccessEnabled，
/// 唔使 multitasking camera access entitlement，切去其他 App 鏡頭繼續。
final class CameraPiPManager: NSObject, ObservableObject {
    @Published var isRunning = false
    @Published var isPiPActive = false
    @Published var errorMessage: String?
    /// 全部靜音狀態，同底部浮動聲音 bar 同步；PiP 暫停掣即係全部靜音開關。
    @Published var isAllMuted = SharedStore.loadMuteState().allMuted
    /// 而家用緊邊個鏡頭；上次揀嘅會記住，下次開 App 自動用返。
    @Published var cameraPosition: AVCaptureDevice.Position =
        CameraPiPManager.savedCameraPosition()
    @Published var isSwitchingCamera = false
    /// 直播方向：橫式時鏡頭 buffer 唔旋轉，小窗先係橫向闊畫面。
    var streamOrientation: LiveOrientation = .portrait {
        didSet {
            sessionQueue.async { [weak self] in self?.applyConnectionSettings(position: self?.cameraPosition ?? .front) }
            // 小窗方向變咗，VTuber 畫布要跟住轉橫/直。
            if vtuberMode != .real { applyVTuberMode() }
        }
    }
    /// 小窗模式：真人鏡頭 / VTuber 左手版 / VTuber 右手版，用戶手動揀。
    @Published var vtuberMode: VTuberMode = .real {
        didSet { applyVTuberMode() }
    }
    private let vtuberRenderer = VTuberRenderer()
    /// 要用 var + @Published：ContentView 三個動作捕捉 Toggle 用
    /// $camera.motionCapture.xxx 綁定，let 會編譯失敗（cannot assign
    /// to property: 'motionCapture' is a 'let' constant，run #19）。
    @Published var motionCapture = MotionCapture()

    private func applyVTuberMode() {
        if vtuberMode == .real {
            vtuberRenderer.stop()
            // 返真人模式先重開鏡頭 session。
            if isRunning {
                sessionQueue.async { [session] in
                    if !session.isRunning { session.startRunning() }
                }
            }
        } else {
            // VTuber 模式停真人鏡頭 session：唔停嘅話 ARKit 面部追蹤
            // 同 AVCaptureSession 搶前鏡頭，畫面會定格。
            sessionQueue.async { [session] in
                if session.isRunning { session.stopRunning() }
            }
            // VTuber 淨係口部追蹤：入 VTuber 自動開聲音開口。
            if !motionCapture.voiceEnabled { motionCapture.voiceEnabled = true }
            vtuberRenderer.capture = motionCapture
            vtuberRenderer.landscape = streamOrientation == .landscape
            vtuberRenderer.start(mode: vtuberMode,
                                 layer: displayView.sampleBufferDisplayLayer)
        }
    }

    let displayView = SampleBufferDisplayView()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "tianranlive.camera.session")
    private var pipController: AVPictureInPictureController?
    private var configured = false
    private var currentInput: AVCaptureDeviceInput?
    private var videoOutput: AVCaptureVideoDataOutput?
    /// 無聲保活播放器：離開 App 後 iOS 會凍結主 App，VTuber renderer
    /// 個 timer 停咗，小窗文太就定格。播緊無聲 audio（audio 背景模式）
    /// 先可以令 App 喺背景繼續畫 VTuber。
    private var keepAlivePlayer: AVAudioPlayer?
    /// 電話打橫時邊邊向上：音量掣向下嗰邊要將鏡頭畫面轉返180度，
    /// 唔係小窗入面個人會倒轉。方向掣仍然係爸B手動揀，呢度只跟打橫嘅左右邊。
    private var deviceFlipped = false

    override init() {
        super.init()
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        // 開 App 嗰陣已經打橫嘅話，初始左右邊都要啱，唔好等轉向先更新。
        deviceFlipped = UIDevice.current.orientation == .landscapeLeft
        NotificationCenter.default.addObserver(
            self, selector: #selector(deviceOrientationChanged),
            name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    @objc private func deviceOrientationChanged() {
        let orientation = UIDevice.current.orientation
        let flipped: Bool
        switch orientation {
        case .landscapeRight: flipped = false
        case .landscapeLeft: flipped = true
        default: return
        }
        guard flipped != deviceFlipped else { return }
        deviceFlipped = flipped
        sessionQueue.async { [weak self] in
            self?.applyConnectionSettings(position: self?.cameraPosition ?? .front)
        }
    }

    private func startKeepAlive() {
        guard keepAlivePlayer == nil else { return }
        // 1 秒 8kHz 16-bit 單聲道無聲 WAV，循環播放。
        var data = Data()
        let sampleRate = 8000
        let byteCount = sampleRate * 2
        func append32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func append16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        data.append("RIFF".data(using: .ascii)!)
        append32(UInt32(36 + byteCount))
        data.append("WAVEfmt ".data(using: .ascii)!)
        append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2))
        append16(2); append16(16)
        data.append("data".data(using: .ascii)!)
        append32(UInt32(byteCount))
        data.append(Data(count: byteCount))
        keepAlivePlayer = try? AVAudioPlayer(data: data)
        keepAlivePlayer?.numberOfLoops = -1
        keepAlivePlayer?.volume = 0
        keepAlivePlayer?.play()
    }

    private func stopKeepAlive() {
        keepAlivePlayer?.stop()
        keepAlivePlayer = nil
    }

    private static let cameraPositionDefaultsKey = "cameraPosition"

    private static func savedCameraPosition() -> AVCaptureDevice.Position {
        UserDefaults.standard.string(forKey: cameraPositionDefaultsKey) == "back"
            ? .back : .front
    }

    func start() {
        Task { @MainActor in
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            var authorized = status == .authorized
            if status == .notDetermined {
                authorized = await AVCaptureDevice.requestAccess(for: .video)
            }
            guard authorized else {
                errorMessage = "未授權用鏡頭，請去「設定 → Live King」開返相機權限。"
                return
            }
            errorMessage = nil
            configureIfNeeded()
            configurePiPIfNeeded()
            startKeepAlive()
            sessionQueue.async { [session] in
                if !session.isRunning { session.startRunning() }
            }
            isRunning = true
        }
    }

    func stop() {
        stopKeepAlive()
        vtuberRenderer.stop()
        pipController?.stopPictureInPicture()
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
        isRunning = false
        isPiPActive = false
    }

    /// 寫入共享靜音狀態，廣播擴充會喺直播中即時套用。
    func setAllMuted(_ muted: Bool) {
        var state = SharedStore.loadMuteState()
        state.microphoneMuted = muted
        state.appAudioMuted = muted
        SharedStore.saveMuteState(state)
        Task { @MainActor in isAllMuted = muted }
    }

    /// 底部浮動聲音 bar 改咗狀態時同步返嚟，令 PiP 暫停掣顯示一致。
    func syncMuteState(_ state: MuteState) {
        Task { @MainActor in isAllMuted = state.allMuted }
    }

    func startPiP() {
        guard let pipController else {
            errorMessage = "呢部裝置唔支援畫中畫小窗。"
            return
        }
        if pipController.isPictureInPicturePossible {
            pipController.startPictureInPicture()
        } else {
            errorMessage = "小窗未準備好，等鏡頭畫面出咗再㩒，或者直接切去其他 App 會自動彈出小窗。"
        }
    }

    /// 切換前／後鏡頭。只換 AVCaptureSession 嘅 input，session、output 同
    /// PiP controller 全部唔郁，所以小窗彈出緊、直播推流緊都可以切，唔使停。
    /// 切去其他 App 之後系統小窗冇自訂掣，要切鏡要返入 App 㩒。
    func switchCamera() {
        guard configured, isRunning, !isSwitchingCamera else { return }
        isSwitchingCamera = true
        let target: AVCaptureDevice.Position =
            cameraPosition == .front ? .back : .front
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let finish: (Bool) -> Void = { success in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isSwitchingCamera = false
                    if success {
                        self.cameraPosition = target
                        self.errorMessage = nil
                        UserDefaults.standard.set(
                            target == .back ? "back" : "front",
                            forKey: Self.cameraPositionDefaultsKey)
                    } else {
                        self.errorMessage = target == .back
                            ? "切換唔到後鏡頭，繼續用前鏡頭。"
                            : "切換唔到前鏡頭，繼續用後鏡頭。"
                    }
                }
            }
            guard let oldInput = self.currentInput,
                  let newInput = Self.makeInput(position: target)
            else {
                finish(false)
                return
            }
            self.session.beginConfiguration()
            self.session.removeInput(oldInput)
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.currentInput = newInput
                self.applyConnectionSettings(position: target)
                self.session.commitConfiguration()
                finish(true)
            } else {
                // 加唔到新鏡頭就裝返舊嗰個，唔好留低冇 input 嘅 session。
                if self.session.canAddInput(oldInput) {
                    self.session.addInput(oldInput)
                }
                self.applyConnectionSettings(
                    position: oldInput.device.position)
                self.session.commitConfiguration()
                finish(false)
            }
        }
    }

    private static func makeInput(
        position: AVCaptureDevice.Position
    ) -> AVCaptureDeviceInput? {
        guard let camera = AVCaptureDevice.default(
            .builtInWideAngleCamera, for: .video, position: position)
        else { return nil }
        return try? AVCaptureDeviceInput(device: camera)
    }

    /// 旋轉同鏡像：前鏡鏡像（好似照鏡），後鏡唔鏡像（文字唔會反轉）。
    private func applyConnectionSettings(position: AVCaptureDevice.Position) {
        guard let connection = videoOutput?.connection(with: .video)
        else { return }
        // 直式固定90度；橫式先分左右邊（180/0）。
        let angle: CGFloat = streamOrientation == .landscape ? (deviceFlipped ? 0 : 180) : 90
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = position == .front
        }
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true

        // PiP 需要 audio session 設定，冇呢步 PiP 會靜默失敗。
        try? AVAudioSession.sharedInstance().setCategory(
            .playAndRecord, mode: .videoChat,
            options: [.mixWithOthers, .defaultToSpeaker])
        try? AVAudioSession.sharedInstance().setActive(true)

        // 用返上次揀嘅鏡頭；嗰個鏡頭搵唔到就退返去另一個。
        let preferred = cameraPosition
        let fallback: AVCaptureDevice.Position =
            preferred == .front ? .back : .front
        guard let input = Self.makeInput(position: preferred)
                ?? Self.makeInput(position: fallback)
        else {
            errorMessage = "搵唔到鏡頭。"
            return
        }
        cameraPosition = input.device.position
        currentInput = input

        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        if session.canAddInput(input) { session.addInput(input) }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: sessionQueue)
        if session.canAddOutput(output) { session.addOutput(output) }
        videoOutput = output

        applyConnectionSettings(position: cameraPosition)
        session.commitConfiguration()

        if session.isMultitaskingCameraAccessSupported {
            session.isMultitaskingCameraAccessEnabled = true
        }
    }

    private func configurePiPIfNeeded() {
        guard pipController == nil,
              AVPictureInPictureController.isPictureInPictureSupported()
        else { return }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayView.sampleBufferDisplayLayer,
            playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.requiresLinearPlayback = true
        controller.delegate = self
        pipController = controller
    }
}

extension CameraPiPManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // VTuber 模式由 renderer 畫角色，唔好俾真人鏡頭畫面覆蓋。
        guard vtuberMode == .real else { return }
        let layer = displayView.sampleBufferDisplayLayer
        if layer.sampleBufferRenderer.status == .failed {
            layer.sampleBufferRenderer.flush()
        }
        layer.sampleBufferRenderer.enqueue(sampleBuffer)
    }
}

extension CameraPiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        // 切去其他 App 時冇得加自訂浮動掣，借 PiP 暫停掣做全部靜音開關：
        // 暫停 = 全部靜音，播放 = 開返聲。鏡頭畫面本身唔受影響。
        setAllMuted(!playing)
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        SharedStore.loadMuteState().allMuted
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime
    ) async {}
}

extension CameraPiPManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in isPiPActive = true }
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in isPiPActive = false }
    }
}

final class SampleBufferDisplayView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        sampleBufferDisplayLayer.videoGravity = .resizeAspectFill
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

struct CameraPreviewView: UIViewRepresentable {
    let manager: CameraPiPManager

    func makeUIView(context: Context) -> SampleBufferDisplayView {
        manager.displayView
    }

    func updateUIView(_ uiView: SampleBufferDisplayView, context: Context) {}
}
