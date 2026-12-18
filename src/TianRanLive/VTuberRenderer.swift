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
            // 角色動作
            let bob = CGFloat(sin(t * 2.4)) * 4 + (capture?.headBob ?? 0) * 30 + (capture?.headPitch ?? 0) * 55
            let sway = (capture?.headSway ?? 0) * 45 + (capture?.headYaw ?? 0) * 80 + (capture?.tilt ?? 0) * 30
            let squash = 1 + CGFloat(sin(t * 2.4)) * 0.012
            let rotation = (capture?.headRoll ?? 0) * 0.7 + (capture?.tilt ?? 0) * 0.12
            let speaking = (capture?.voiceEnabled == true || capture?.faceEnabled == true) ? (capture?.mouthOpen ?? false) : sin(t * 9.0) > 0
            if let baseImage, let head = speaking ? headOpen : headClosed {
                // 分層骨架：車廂+身體+軚盤固定，個頭獨立擰/點/側。
                // 填滿小窗高度，唔好右邊留黑；闊度輕微裁邊。
                let vh: CGFloat = size.height
                let vw = vh * baseImage.size.width / baseImage.size.height
                let breathe = 1 + CGFloat(sin(t * 2.0)) * 0.004
                let rect = CGRect(x: (size.width - vw * breathe) / 2,
                                  y: (size.height - vh) / 2 + CGFloat(sin(t * 2.0)) * 1.5,
                                  width: vw * breathe, height: vh)
                baseImage.draw(in: rect)
                let pivotX = rect.minX + rect.width * 0.57
                let pivotY = rect.minY + rect.height * 0.44
                let headDX = (capture?.headYaw ?? 0) * 38 + (capture?.headSway ?? 0) * 14
                let headDY = (capture?.headPitch ?? 0) * 30 + (capture?.headBob ?? 0) * 10
                let headRoll = (capture?.headRoll ?? 0) * 0.65 + (capture?.tilt ?? 0) * 0.08
                let turnSquash = 1 - min(abs(capture?.headYaw ?? 0), 0.7) * 0.22
                ctx.cgContext.saveGState()
                ctx.cgContext.translateBy(x: pivotX + headDX, y: pivotY + headDY)
                ctx.cgContext.rotate(by: headRoll)
                ctx.cgContext.scaleBy(x: turnSquash, y: 1)
                ctx.cgContext.translateBy(x: -pivotX, y: -pivotY)
                head.draw(in: rect)
                ctx.cgContext.restoreGState()
                if let handImage, capture?.handSeen == true {
                    let handDX = ((capture?.handX ?? 0.5) - 0.5) * 70
                    let handDY = (0.5 - (capture?.handY ?? 0.5)) * 70
                    handImage.draw(in: rect.offsetBy(dx: handDX, dy: handDY))
                }
            } else if let van = speaking ? openImage : closedImage {
                let vw: CGFloat = 330
                let vh = vw * van.size.height / van.size.width
                let rect = CGRect(x: (size.width - vw) / 2 + sway,
                                  y: (size.height - vh) / 2 + bob,
                                  width: vw, height: vh * squash)
                van.draw(in: rect)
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
