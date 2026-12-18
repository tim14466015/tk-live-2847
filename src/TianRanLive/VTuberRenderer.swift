import AVFoundation
import UIKit

/// VTuber 小窗模式：真人鏡頭 / 2D 簡單版 / 2D 進階版。
/// 簡單版：卡通的士頭像，自動眨眼（縮放眼睛位置閃爍）+ 講嘢節奏開合嘴巴效果（上下彈跳）。
/// 進階版：加埋左右搖擺、表情輪換光暈同星星粒子，動作豐富啲。
/// 兩版都係本地即時繪製入 PiP 小窗，唔使出鏡，保護私隱。
enum VTuberMode: String, CaseIterable, Identifiable {
    case real = "真人鏡頭"
    case simple = "VTuber 2D 簡單版"
    case advanced = "VTuber 2D 進階版"
    var id: String { rawValue }
}

final class VTuberRenderer {
    var capture: MotionCapture?
    private var timer: DispatchSourceTimer?
    private let renderQueue = DispatchQueue(label: "liveking.vtuber.render")
    private var startDate = Date()
    private var frameIndex: Int64 = 0
    private let width = 360
    private let height = 480
    private let closedImage: UIImage? = VTuberRenderer.load("vtuber-closed")
    private let openImage: UIImage? = VTuberRenderer.load("vtuber-open")
    private let baseImage: UIImage? = VTuberRenderer.load("vtuber-base")
    private let headClosed: UIImage? = VTuberRenderer.load("vtuber-head-closed")
    private let headOpen: UIImage? = VTuberRenderer.load("vtuber-head-open")
    private let handImage: UIImage? = VTuberRenderer.load("vtuber-hand")
    private static func load(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    func start(mode: VTuberMode, layer: AVSampleBufferDisplayLayer) {
        stop()
        guard mode != .real else { return }
        startDate = Date()
        frameIndex = 0
        // 切模式先清走真人鏡頭最後一格，唔好定格喺舊畫面。
        // flushAndRemoveImage 係 AVSampleBufferDisplayLayer 嘅方法，
        // sampleBufferRenderer（AVSampleBufferVideoRenderer）冇呢個成員。
        layer.flushAndRemoveImage()
        // 背景 queue 畫幀，唔好塞住主線程令成個 App 定格。
        let source = DispatchSource.makeTimerSource(queue: renderQueue)
        source.schedule(deadline: .now(), repeating: 1.0 / 15.0)
        source.setEventHandler { [weak self] in
            guard let self, let buffer = self.makeFrame(mode: mode) else { return }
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

    private func makeFrame(mode: VTuberMode) -> CMSampleBuffer? {
        let t = Date().timeIntervalSince(startDate)
        let size = CGSize(width: width, height: height)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            // 背景：黃底（同品牌一致），進階版加漸變光暈
            UIColor(red: 0.08, green: 0.08, blue: 0.11, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if mode == .advanced {
                let hue = CGFloat((sin(t * 0.7) + 1) / 2)
                UIColor(hue: 0.08 + hue * 0.06, saturation: 0.9, brightness: 1, alpha: 0.35).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 30, y: 90, width: 300, height: 300))
            }
            // 角色動作（v0.4.9 暫時版）：成個上半身輕搖，唔分開擰頭，
            // 避免頭層切口令條頸斷開。分層圖重畫好先恢復獨立擰頭。
            func clamp(_ v: CGFloat, _ limit: CGFloat) -> CGFloat { max(-limit, min(limit, v)) }
            let bob = clamp(CGFloat(sin(t * 2.4)) * 2 + (capture?.headBob ?? 0) * 8 + (capture?.headPitch ?? 0) * 12, 7)
            let sway = clamp((capture?.headSway ?? 0) * 10 + (capture?.headYaw ?? 0) * 16 + (capture?.tilt ?? 0) * 8, 10)
            let rotation = clamp((capture?.headRoll ?? 0) * 0.10 + (capture?.tilt ?? 0) * 0.04, 0.035)
            let speaking = (capture?.voiceEnabled == true || capture?.faceEnabled == true) ? (capture?.mouthOpen ?? false) : sin(t * 9.0) > 0
            if let character = speaking ? openImage : closedImage {
                // 填滿小窗高度，唔好右邊留黑；闊度輕微裁邊。
                let vh: CGFloat = size.height * 1.04
                let vw = vh * character.size.width / character.size.height
                let rect = CGRect(x: (size.width - vw) / 2 + sway,
                                  y: (size.height - vh) / 2 + bob,
                                  width: vw, height: vh)
                let pivotX = rect.minX + rect.width * 0.55
                let pivotY = rect.minY + rect.height * 0.75
                ctx.cgContext.saveGState()
                ctx.cgContext.translateBy(x: pivotX, y: pivotY)
                ctx.cgContext.rotate(by: rotation)
                ctx.cgContext.translateBy(x: -pivotX, y: -pivotY)
                character.draw(in: rect)
                ctx.cgContext.restoreGState()
                if let handImage, capture?.handSeen == true {
                    let handDX = clamp(((capture?.handX ?? 0.5) - 0.5) * 36, 18)
                    let handDY = clamp((0.5 - (capture?.handY ?? 0.5)) * 36, 18)
                    handImage.draw(in: rect.offsetBy(dx: handDX, dy: handDY))
                }
            }
            // 完全眯眯眼，唔使眨眼動畫。
            if mode == .advanced {
                // 星星粒子
                UIColor.white.setFill()
                for i in 0..<10 {
                    let phase = t * 1.5 + Double(i) * 0.9
                    let x = CGFloat((sin(phase) + 1) / 2) * size.width
                    let y = CGFloat((cos(phase * 1.3) + 1) / 2) * size.height
                    ctx.cgContext.fillEllipse(in: CGRect(x: x, y: y, width: 8, height: 8))
                }
                // 底部 LIVE 標誌
                UIColor.systemRed.setFill()
                let badge = CGRect(x: 124, y: 409, width: 112, height: 39)
                UIBezierPath(roundedRect: badge, cornerRadius: 19).fill()
                let text = "● LIVE" as NSString
                text.draw(in: badge.insetBy(dx: 14, dy: 7),
                          withAttributes: [.font: UIFont.boldSystemFont(ofSize: 21),
                                           .foregroundColor: UIColor.white])
            }
        }
        frameIndex += 1
        return Self.sampleBuffer(from: image, width: width, height: height, frame: frameIndex)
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
