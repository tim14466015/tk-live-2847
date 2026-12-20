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
    /// 小窗方向：橫式小窗用 480×360 畫布，文太先會跟住橫，唔會直圖塞入橫窗留黑邊。
    var landscape = false { didSet { if landscape != oldValue { warpCache = [:] } } }
    private var width: Int { landscape ? 480 : 360 }
    private var height: Int { landscape ? 360 : 450 }
    private let closedImage: UIImage? = VTuberRenderer.load("vtuber-closed")
    private let openImage: UIImage? = VTuberRenderer.load("vtuber-open")
    private let baseImage: UIImage? = VTuberRenderer.load("vtuber-base")
    private let headClosed: UIImage? = VTuberRenderer.load("vtuber-head-closed")
    private let headOpen: UIImage? = VTuberRenderer.load("vtuber-head-open")
    private let handImage: UIImage? = VTuberRenderer.load("vtuber-hand")
    // 進階版扭曲法資產（爸B逐格驗收 v34 參數）：車廂背景、頭部輪廓、背景範圍。
    private var warpCache: [String: [UInt8]] = [:]
    private func warpAsset(_ name: String) -> [UInt8]? {
        if let cached = warpCache[name] { return cached }
        guard let data = Self.pixels(VTuberRenderer.load(name), width: width, height: height) else { return nil }
        warpCache[name] = data
        return data
    }
    private var warpClosed: [UInt8]? { warpAsset("vtuber-closed") }
    private var warpOpen: [UInt8]? { warpAsset("vtuber-open") }
    private var warpCabin: [UInt8]? { warpAsset("vtuber-cabin") }
    private var warpHeadMask: [UInt8]? { warpAsset("vtuber-head-mask") }
    private var warpBgMask: [UInt8]? { warpAsset("vtuber-bg-mask") }
    private static func pixels(_ image: UIImage?, width: Int, height: Int) -> [UInt8]? {
        guard let cg = image?.cgImage else { return nil }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // 直窗 cover 裁左右；橫窗 fit 全身置中，唔好裁到變大頭相，
        // 兩邊空位用深色車廂色填，唔留死黑。
        ctx.setFillColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // 橫窗：先鋪車廂背景填滿兩邊，文太全身置中，唔留黑邊。
        if width > height, let cabin = VTuberRenderer.load("vtuber-cabin")?.cgImage {
            let cs = max(CGFloat(width) / CGFloat(cabin.width), CGFloat(height) / CGFloat(cabin.height))
            let cw = CGFloat(cabin.width) * cs, ch = CGFloat(cabin.height) * cs
            ctx.draw(cabin, in: CGRect(x: (CGFloat(width) - cw) / 2, y: (CGFloat(height) - ch) / 2, width: cw, height: ch))
        }
        let scale = width > height
            ? CGFloat(height) / CGFloat(cg.height)
            : max(CGFloat(width) / CGFloat(cg.width), CGFloat(height) / CGFloat(cg.height))
        let vw = CGFloat(cg.width) * scale, vh = CGFloat(cg.height) * scale
        ctx.draw(cg, in: CGRect(x: (CGFloat(width) - vw) / 2, y: (CGFloat(height) - vh) / 2, width: vw, height: vh))
        return data
    }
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

    /// 進階版：連續扭曲。頭部剛性跟面部追蹤、頸部拉伸、衣領同背景固定；
    /// 手部細幅度繞軚盤中心轉，順住弧線上落。參數跟爸B驗收嘅 v34 預覽一致。
    private func warpImage(t: Double) -> UIImage? {
        let speaking = (capture?.voiceEnabled == true || capture?.faceEnabled == true) ? (capture?.mouthOpen ?? false) : sin(t * 9.0) > 0
        guard let src = speaking ? warpOpen : warpClosed,
              let cabin = warpCabin, let headMask = warpHeadMask, let bgMask = warpBgMask else { return nil }
        func clamp(_ v: Double, _ limit: Double) -> Double { max(-limit, min(limit, v)) }
        let headAngle = capture?.faceEnabled == true
            ? clamp(Double(capture?.headRoll ?? 0) * 0.35 + Double(capture?.tilt ?? 0) * 0.10, 0.114)
            : sin(t * 1.4) * 0.06
        let headYaw = capture?.faceEnabled == true
            ? clamp(Double(capture?.headYaw ?? 0) * 14 + Double(capture?.headSway ?? 0) * 8, 4)
            : sin(t * 1.4) * 3
        let handAngle = capture?.handSeen == true
            ? clamp((Double(capture?.handX ?? 0.5) - 0.5) * 0.24, 0.061)
            : sin(t * 1.1) * 0.03
        let W = width, H = height
        var out = [UInt8](repeating: 255, count: W * H * 4)
        let pivotX = Double(W) * 0.57, pivotY = Double(H) * 0.50
        let wheelX = Double(W) * 0.86, wheelY = Double(H) * 1.13
        func sample(_ data: [UInt8], _ sx: Double, _ sy: Double, _ ch: Int) -> Double {
            let x = min(max(sx, 0), Double(W - 1)), y = min(max(sy, 0), Double(H - 1))
            let x0 = Int(x), y0 = Int(y)
            let x1 = min(x0 + 1, W - 1), y1 = min(y0 + 1, H - 1)
            let fx = x - Double(x0), fy = y - Double(y0)
            let a = Double(data[(y0 * W + x0) * 4 + ch]), b = Double(data[(y0 * W + x1) * 4 + ch])
            let c = Double(data[(y1 * W + x0) * 4 + ch]), d = Double(data[(y1 * W + x1) * 4 + ch])
            return a * (1 - fx) * (1 - fy) + b * fx * (1 - fy) + c * (1 - fx) * fy + d * fx * fy
        }
        for y in 0..<H {
            let yn = Double(y) / Double(H)
            var wHead = min(max((0.52 - yn) / 0.10, 0), 1)
            wHead = wHead * wHead * (3 - 2 * wHead)
            let handCut = min(max((Double(y) - Double(H) * 0.51) / (Double(H) * 0.16), 0), 1)
            for x in 0..<W {
                let dx = Double(x) - pivotX - headYaw * wHead
                let dy = Double(y) - pivotY
                let a = -headAngle * wHead
                let sx = pivotX + dx * cos(a) - dy * sin(a) + headYaw * wHead
                let sy = pivotY + dx * sin(a) + dy * cos(a)
                let hm = sample(headMask, sx, sy, 0) / 255
                let bgm = Double(bgMask[(y * W + x) * 4]) / 255
                // 手部扭曲：繞軚盤中心、只限下半身、細幅度。
                let gdx = (Double(x) - Double(W) * 0.32) / (Double(W) * 0.39)
                let gdy = (Double(y) - Double(H) * 0.76) / (Double(H) * 0.31)
                let hw = exp(-(gdx * gdx + gdy * gdy)) * handCut
                let ha = -handAngle * hw
                let hdx = Double(x) - wheelX, hdy = Double(y) - wheelY
                let hsx = wheelX + hdx * cos(ha) - hdy * sin(ha)
                let hsy = wheelY + hdx * sin(ha) + hdy * cos(ha)
                for ch in 0..<3 {
                    let canvas = Double(src[(y * W + x) * 4 + ch]) * (1 - bgm)
                        + Double(cabin[(y * W + x) * 4 + ch]) * bgm
                    var v = canvas * (1 - hm) + sample(src, sx, sy, ch) * hm
                    // 手部扭曲喺合成圖上面連續做，唔切手。
                    let hv = sample(src, hsx, hsy, ch) * (1 - bgm)
                        + Double(cabin[(y * W + x) * 4 + ch]) * bgm
                    let blend = min(hw * 1.6, 1)
                    v = v * (1 - blend) + hv * blend
                    out[(y * W + x) * 4 + ch] = UInt8(min(max(v, 0), 255))
                }
            }
        }
        guard let ctx = CGContext(data: &out, width: W, height: H, bitsPerComponent: 8,
                                  bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else { return nil }
        return UIImage(cgImage: cg)
    }

    private func makeFrame(mode: VTuberMode) -> CMSampleBuffer? {
        let t = Date().timeIntervalSince(startDate)
        if mode == .advanced, let image = warpImage(t: t) {
            frameIndex += 1
            return Self.sampleBuffer(from: image, width: width, height: height, frame: frameIndex)
        }
        let size = CGSize(width: width, height: height)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            // 背景：黃底（同品牌一致），進階版加漸變光暈
            UIColor(red: 0.08, green: 0.08, blue: 0.11, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if size.width > size.height, let cabin = VTuberRenderer.load("vtuber-cabin") {
                let cs = max(size.width / cabin.size.width, size.height / cabin.size.height)
                let cw = cabin.size.width * cs, ch = cabin.size.height * cs
                cabin.draw(in: CGRect(x: (size.width - cw) / 2, y: (size.height - ch) / 2, width: cw, height: ch))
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
