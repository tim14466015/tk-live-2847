import AVFoundation
import AVKit
import SwiftUI

/// 前置鏡頭畫中畫小窗。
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

    let displayView = SampleBufferDisplayView()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "tianranlive.camera.session")
    private var pipController: AVPictureInPictureController?
    private var configured = false

    func start() {
        Task { @MainActor in
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            var authorized = status == .authorized
            if status == .notDetermined {
                authorized = await AVCaptureDevice.requestAccess(for: .video)
            }
            guard authorized else {
                errorMessage = "未授權用鏡頭，請去「設定 → 天然直播」開返相機權限。"
                return
            }
            errorMessage = nil
            configureIfNeeded()
            configurePiPIfNeeded()
            sessionQueue.async { [session] in
                if !session.isRunning { session.startRunning() }
            }
            isRunning = true
        }
    }

    func stop() {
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

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true

        // PiP 需要 audio session 設定，冇呢步 PiP 會靜默失敗。
        try? AVAudioSession.sharedInstance().setCategory(
            .playAndRecord, mode: .videoChat,
            options: [.mixWithOthers, .defaultToSpeaker])
        try? AVAudioSession.sharedInstance().setActive(true)

        guard
            let camera = AVCaptureDevice.default(
                .builtInWideAngleCamera, for: .video, position: .front),
            let input = try? AVCaptureDeviceInput(device: camera)
        else {
            errorMessage = "搵唔到前置鏡頭。"
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        if session.canAddInput(input) { session.addInput(input) }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: sessionQueue)
        if session.canAddOutput(output) { session.addOutput(output) }

        if let connection = output.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
        }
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
