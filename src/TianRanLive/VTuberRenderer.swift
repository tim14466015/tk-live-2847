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
    private var timer: Timer?
    private var startDate = Date()
    private let width = 480
    private let height = 640
    private lazy var closedImage: UIImage? = Self.load("vtuber-closed")
    private lazy var openImage: UIImage? = Self.load("vtuber-open")
    private static func load(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    func start(mode: VTuberMode, layer: AVSampleBufferDisplayLayer) {
        stop()
        guard mode != .real else { return }
        startDate = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            guard let self, let buffer = self.makeFrame(mode: mode) else { return }
            if layer.sampleBufferRenderer.status == .failed {
                layer.sampleBufferRenderer.flush()
            }
            layer.sampleBufferRenderer.enqueue(buffer)
        }
    }

    func stop() {
        timer?.invalidate()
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
                ctx.cgContext.fillEllipse(in: CGRect(x: 40, y: 120, width: 400, height: 400))
            }
            // 角色動作
            let bob = CGFloat(sin(t * 4.2)) * (mode == .advanced ? 14 : 8) + (capture?.headBob ?? 0) * 18
            let sway = (mode == .advanced ? CGFloat(sin(t * 2.1)) * 18 : 0) + (capture?.headSway ?? 0) * 26 + (capture?.tilt ?? 0) * 22
            let squash = 1 + CGFloat(sin(t * 8.4)) * 0.02
            let speaking = (capture?.voiceEnabled == true || capture?.faceEnabled == true) ? (capture?.mouthOpen ?? false) : sin(t * 9.0) > 0
            if let van = speaking ? openImage : closedImage {
                let vw: CGFloat = 440
                let vh = vw * van.size.height / van.size.width
                let rect = CGRect(x: (size.width - vw) / 2 + sway,
                                  y: (size.height - vh) / 2 + bob,
                                  width: vw, height: vh * squash)
                van.draw(in: rect)
            }
            // 完全眯眯眼，唔使眨眼動畫。
            }
            if mode == .advanced {
                // 星星粒子
                UIColor.white.setFill()
                for i in 0..<10 {
                    let phase = t * 1.5 + Double(i) * 0.9
                    let x = CGFloat((sin(phase) + 1) / 2) * size.width
                    let y = CGFloat((cos(phase * 1.3) + 1) / 2) * size.height
                    ctx.cgContext.fillEllipse(in: CGRect(x: x, y: y, width: 10, height: 10))
                }
                // 底部 LIVE 標誌
                UIColor.systemRed.setFill()
                let badge = CGRect(x: 165, y: 545, width: 150, height: 52)
                UIBezierPath(roundedRect: badge, cornerRadius: 26).fill()
                let text = "● LIVE" as NSString
                text.draw(in: badge.insetBy(dx: 18, dy: 10),
                          withAttributes: [.font: UIFont.boldSystemFont(ofSize: 28),
                                           .foregroundColor: UIColor.white])
            }
        }
        return Self.sampleBuffer(from: image, width: width, height: height)
    }

    private static func sampleBuffer(from image: UIImage, width: Int, height: Int) -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32ARGB, attrs as CFDictionary,
                                  &pixelBuffer) == kCVReturnSuccess,
              let buffer = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue),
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
        return sampleBuffer
    }
}
