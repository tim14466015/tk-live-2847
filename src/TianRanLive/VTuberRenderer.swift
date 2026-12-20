import AVFoundation
import UIKit

/// VTuber 小窗模式：真人鏡頭 / VTuber 左手版 / VTuber 右手版。
/// 爸B 2026-12-20 決定：唔分簡單版進階版，單一版本，淨係口部追蹤
/// （講嘢開口、唔講合口），唔做頭部扭曲/追蹤，成個畫面固定。
enum VTuberMode: String, CaseIterable, Identifiable {
    case real = "真人鏡頭"
    case leftHand = "VTuber 左手版"
    case rightHand = "VTuber 右手版"
    var id: String { rawValue }
}

final class VTuberRenderer {
    var capture: MotionCapture?
    private var timer: DispatchSourceTimer?
    private let renderQueue = DispatchQueue(label: "liveking.vtuber.render")
    private var frameIndex: Int64 = 0
    /// 小窗方向：橫式成個小窗係 16:9 橫窗（480×270），直式 4:5（360×450）。
    /// 方向由爸B手動揀，唔跟系統。
    var landscape = false
    private var width: Int { landscape ? 480 : 360 }
    private var height: Int { landscape ? 270 : 450 }

    private static func decode(_ base64: String) -> UIImage? {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }
    private lazy var leftClosed: UIImage? = Self.decode(VTuberAssets.leftClosed)
    private lazy var leftMouth: UIImage? = Self.decode(VTuberAssets.leftMouth)
    private lazy var rightClosed: UIImage? = Self.decode(VTuberAssets.rightClosed)
    private lazy var rightMouth: UIImage? = Self.decode(VTuberAssets.rightMouth)
    /// 預先畫好四格（左/右 × 開口/合口 × 直/橫），每幀直接用，唔使重畫。
    private var frameCache: [String: UIImage] = [:]

    func start(mode: VTuberMode, layer: AVSampleBufferDisplayLayer) {
        stop()
        guard mode != .real else { return }
        frameIndex = 0
        // 切模式先清走真人鏡頭最後一格，唔好定格喺舊畫面。
        layer.flushAndRemoveImage()
        let source = DispatchSource.makeTimerSource(queue: renderQueue)
        source.schedule(deadline: .now(), repeating: 1.0 / 15.0)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let speaking = self.capture?.voiceEnabled == true
                && (self.capture?.mouthOpen ?? false)
            guard let image = self.frame(mode: mode, speaking: speaking) else { return }
            self.frameIndex += 1
            guard let buffer = Self.sampleBuffer(
                from: image, width: self.width, height: self.height,
                frame: self.frameIndex) else { return }
            if layer.sampleBufferRenderer.status == .failed {
                layer.sampleBufferRenderer.flush()
            }
            layer.sampleBufferRenderer.enqueue(buffer)
        }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func frame(mode: VTuberMode, speaking: Bool) -> UIImage? {
        let key = "\(mode.rawValue)-\(speaking)-\(landscape)"
        if let cached = frameCache[key] { return cached }
        let closed = mode == .leftHand ? leftClosed : rightClosed
        let mouth = mode == .leftHand ? leftMouth : rightMouth
        guard let closed else { return nil }
        let size = CGSize(width: width, height: height)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            // 16:9 原圖：橫窗啱啱填滿；直窗 cover 裁左右、以文太（約 55% 闊）
            // 為中心，成個上半身高度完整，唔留黑邊、唔變大頭相。
            let scale = max(size.width / closed.size.width,
                            size.height / closed.size.height)
            let vw = closed.size.width * scale
            let vh = closed.size.height * scale
            var x = size.width / 2 - vw * 0.55
            x = min(0, max(size.width - vw, x))
            let rect = CGRect(x: x, y: (size.height - vh) / 2,
                              width: vw, height: vh)
            closed.draw(in: rect)
            if speaking, let mouth {
                // 嘴部 patch 喺原圖嘅位置（1280×720 座標 600,200 大小 160×100）。
                let mouthRect = CGRect(
                    x: rect.minX + rect.width * (600.0 / 1280.0),
                    y: rect.minY + rect.height * (200.0 / 720.0),
                    width: rect.width * (160.0 / 1280.0),
                    height: rect.height * (100.0 / 720.0))
                mouth.draw(in: mouthRect)
            }
        }
        frameCache[key] = image
        return image
    }

    private static func sampleBuffer(from image: UIImage, width: Int, height: Int, frame: Int64) -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA, attrs as CFDictionary,
                                  &pixelBuffer) == kCVReturnSuccess,
              let buffer = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let cgImage = image.cgImage else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 15),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer,
            formatDescription: format, sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer)
        if let sampleBuffer,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(
               sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        return sampleBuffer
    }
}
