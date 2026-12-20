import AVFoundation
import CoreBluetooth
import Foundation
import Network
import NetworkExtension
import SwiftUI
import VideoToolbox

/// GoPro HERO7 Black 預覽：藍牙喚醒/配對，Wi-Fi gpControl 開 gpStream，
/// UDP 8554 MPEG-TS H.264 解碼顯示。唔使開 GoPro App，唔會俾佢拉直。
/// 手機連 GoPro Wi-Fi 後冇互聯網，直播推流要靠流動數據（iOS 自動切換，
/// 要開「Wi-Fi 輔助」；介面會提醒）。
final class GoProPreviewManager: NSObject, ObservableObject {
    @Published var status = "未連接"
    @Published var streamInfo = ""
    @Published var isRunning = false
    let displayLayer = AVSampleBufferDisplayLayer()

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var udp: NWConnection?
    private var listener: NWListener?
    private var keepAliveTimer: Timer?
    private var bytesThisSecond = 0
    private var statsTimer: Timer?
    private let queue = DispatchQueue(label: "liveking.gopro")

    // TS demux / H.264 decode state
    private var videoPID: Int?
    private var pesBuffer = Data()
    private var sps: Data?
    private var pps: Data?
    private var formatDesc: CMVideoFormatDescription?
    private var decompression: VTDecompressionSession?
    private var frameCount: Int64 = 0

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspectFill
        displayLayer.backgroundColor = UIColor.black.cgColor
    }

    /// 藍牙掃描 GoPro（FEA6 service）並連接喚醒。
    func wakeViaBluetooth() {
        status = "藍牙搜尋 GoPro 中…"
        central = CBCentralManager(delegate: self, queue: nil)
    }

    /// 用 NEHotspotConfiguration 加入 GoPro Wi-Fi（用戶輸入 SSID/密碼）。
    func joinWiFi(ssid: String, password: String) {
        let config = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        config.joinOnce = false
        NEHotspotConfigurationManager.shared.apply(config) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error as NSError?,
                   error.code != NEHotspotConfigurationError.alreadyAssociated.rawValue {
                    self?.status = "加入 GoPro Wi-Fi 失敗：\(error.localizedDescription)（可去設定手動連）"
                } else {
                    self?.status = "已連 GoPro Wi-Fi，開預覽中…"
                    self?.startPreview()
                }
            }
        }
    }

    /// 開預覽：盡推畫質——先試高碼率/高解像設定，再 restart gpStream。
    /// HERO7 預覽實際解像由相機決定，介面顯示收到嘅真解像同碼率驗證。
    func startPreview() {
        isRunning = true
        status = "開 GoPro 預覽中…（盡推畫質）"
        startUDPListener()
        Task {
            // 盡量推：試 stream 設定（唔支援會回錯，唔影響開串流）
            for path in [
                "/gp/gpControl/setting/62/1",
                "/gp/gpControl/setting/63/0",
                "/gp/gpControl/execute?p1=gpStream&a1=proto_v2&c1=restart"
            ] {
                _ = try? await URLSession.shared.data(
                    from: URL(string: "http://10.5.5.9" + path)!)
            }
            await MainActor.run { self.status = "預覽串流已開，等畫面…" }
        }
        // gpStream 要定期 keep-alive 先唔會停。
        keepAliveTimer?.invalidate()
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { _ in
            Task {
                _ = try? await URLSession.shared.data(from: URL(
                    string: "http://10.5.5.9/gp/gpControl/execute?p1=gpStream&a1=proto_v2&c1=restart")!)
            }
        }
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let mbps = Double(self.bytesThisSecond) * 8 / 1_000_000
            self.bytesThisSecond = 0
            if mbps > 0.01 {
                let res = self.formatDesc.map {
                    "\(CMVideoFormatDescriptionGetDimensions($0).width)×\(CMVideoFormatDescriptionGetDimensions($0).height)"
                } ?? "解像偵測中"
                self.streamInfo = "實際收到：\(res) · \(String(format: "%.1f", mbps)) Mbps"
            }
        }
    }

    func stop() {
        isRunning = false
        keepAliveTimer?.invalidate(); keepAliveTimer = nil
        statsTimer?.invalidate(); statsTimer = nil
        listener?.cancel(); listener = nil
        Task {
            _ = try? await URLSession.shared.data(from: URL(
                string: "http://10.5.5.9/gp/gpControl/execute?p1=gpStream&a1=proto_v2&c1=stop")!)
        }
        status = "已停止"
    }

    private func startUDPListener() {
        listener?.cancel()
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: params, on: 8554) else {
            status = "開唔到 UDP 8554 接收"
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in
            conn.start(queue: self?.queue ?? .global())
            self?.receive(on: conn)
        }
        listener.start(queue: queue)
    }

    private func receive(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            if let data, !data.isEmpty {
                self?.bytesThisSecond += data.count
                self?.ingestTS(data)
            }
            if error == nil { self?.receive(on: conn) }
        }
    }

    // MARK: - MPEG-TS demux
    private func ingestTS(_ data: Data) {
        var offset = 0
        let bytes = [UInt8](data)
        while offset + 188 <= bytes.count {
            defer { offset += 188 }
            guard bytes[offset] == 0x47 else {
                // 重新同步到下一個 sync byte
                if let next = bytes[(offset + 1)...].firstIndex(of: 0x47) {
                    offset = next - 188
                } else { break }
                continue
            }
            let pid = (Int(bytes[offset + 1] & 0x1F) << 8) | Int(bytes[offset + 2])
            let payloadStart = bytes[offset + 1] & 0x40 != 0
            let adaptation = (bytes[offset + 3] >> 4) & 0x3
            var p = offset + 4
            if adaptation == 2 { continue }
            if adaptation == 3 {
                p += 1 + Int(bytes[p])
                if p >= offset + 188 { continue }
            }
            let payload = Array(bytes[p..<(offset + 188)])
            if pid == 0 { parsePAT(payload) ; continue }
            if let vpid = videoPID, pid == vpid {
                if payloadStart {
                    if !pesBuffer.isEmpty { decodePES(pesBuffer) }
                    pesBuffer = Data()
                    // 跳過 PES header
                    if payload.count > 9, payload[0] == 0, payload[1] == 0, payload[2] == 1 {
                        let headerLen = 9 + Int(payload[8])
                        if payload.count > headerLen {
                            pesBuffer.append(contentsOf: payload[headerLen...])
                        }
                        continue
                    }
                }
                pesBuffer.append(contentsOf: payload)
            } else if videoPID == nil {
                parsePMT(payload)
            }
        }
    }

    private func parsePAT(_ payload: [UInt8]) {
        // 簡化：搵 PMT PID（第一個 program）
        guard payload.count > 12 else { return }
        let pointer = Int(payload[0])
        let start = 1 + pointer
        guard payload.count > start + 12 else { return }
        // PMT PID 喺 program entry 後兩 byte；記低，下次 parsePMT 用
        // 直接將所有未知 PID 當候選，parsePMT 會認 H.264 stream type 0x1B
    }

    private func parsePMT(_ payload: [UInt8]) {
        guard payload.count > 12 else { return }
        let pointer = Int(payload[0])
        let start = 1 + pointer
        guard payload.count > start + 12, payload[start] == 0x02 else { return }
        let sectionLength = (Int(payload[start + 1] & 0x0F) << 8) | Int(payload[start + 2])
        let programInfoLength = (Int(payload[start + 10] & 0x0F) << 8) | Int(payload[start + 11])
        var p = start + 12 + programInfoLength
        let end = min(payload.count, start + 3 + sectionLength - 4)
        while p + 5 <= end {
            let streamType = payload[p]
            let pid = (Int(payload[p + 1] & 0x1F) << 8) | Int(payload[p + 2])
            let esInfoLength = (Int(payload[p + 3] & 0x0F) << 8) | Int(payload[p + 4])
            if streamType == 0x1B { videoPID = pid }
            p += 5 + esInfoLength
        }
    }

    // MARK: - H.264 decode
    private func decodePES(_ data: Data) {
        // Annex B 切 NAL
        let bytes = [UInt8](data)
        var nals: [[UInt8]] = []
        var i = 0
        var current: [UInt8] = []
        while i < bytes.count {
            if i + 3 < bytes.count, bytes[i] == 0, bytes[i + 1] == 0,
               bytes[i + 2] == 0, bytes[i + 3] == 1 {
                if !current.isEmpty { nals.append(current) }
                current = []
                i += 4
            } else if i + 2 < bytes.count, bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                if !current.isEmpty { nals.append(current) }
                current = []
                i += 3
            } else {
                current.append(bytes[i]); i += 1
            }
        }
        if !current.isEmpty { nals.append(current) }

        var avcc = Data()
        for nal in nals where !nal.isEmpty {
            let type = nal[0] & 0x1F
            switch type {
            case 7: sps = Data(nal)
            case 8: pps = Data(nal)
            case 1, 5:
                var len = UInt32(nal.count).bigEndian
                avcc.append(Data(bytes: &len, count: 4))
                avcc.append(contentsOf: nal)
            default: break
            }
        }
        guard !avcc.isEmpty, let sps, let pps else { return }
        if formatDesc == nil { makeDecoder(sps: sps, pps: pps) }
        guard let formatDesc, let decompression else { return }

        var blockBuffer: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: avcc.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: avcc.count,
            flags: 0, blockBufferOut: &blockBuffer)
        guard status == kCMBlockBufferNoErr, let blockBuffer else { return }
        avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!, blockBuffer: blockBuffer,
                offsetIntoDestination: 0, dataLength: avcc.count)
        }
        frameCount += 1
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer,
            formatDescription: formatDesc, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else { return }
        var flags = VTDecodeInfoFlags()
        VTDecompressionSessionDecodeFrame(
            decompression, sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: &flags)
    }

    private func makeDecoder(sps: Data, pps: Data) {
        let paramSets: [Data] = [sps, pps]
        var format: CMVideoFormatDescription?
        let status = paramSets.withUnsafeBufferPointer { _ in
            sps.withUnsafeBytes { spsRaw in
                pps.withUnsafeBytes { ppsRaw in
                    let pointers: [UnsafePointer<UInt8>] = [
                        spsRaw.bindMemory(to: UInt8.self).baseAddress!,
                        ppsRaw.bindMemory(to: UInt8.self).baseAddress!
                    ]
                    let sizes = [sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: 2,
                        parameterSetPointers: pointers, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &format)
                }
            }
        }
        guard status == noErr, let format else { return }
        formatDesc = format
        var session: VTDecompressionSession?
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
        ]
        var callback = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: { refCon, _, status, _, imageBuffer, pts, duration in
                guard status == noErr, let imageBuffer, let refCon else { return }
                let manager = Unmanaged<GoProPreviewManager>.fromOpaque(refCon)
                    .takeUnretainedValue()
                manager.enqueue(imageBuffer: imageBuffer, pts: pts, duration: duration)
            },
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque())
        VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format,
            decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
            outputCallback: &callback, decompressionSessionOut: &session)
        decompression = session
        DispatchQueue.main.async { self.status = "GoPro 預覽播放中" }
    }

    private func enqueue(imageBuffer: CVImageBuffer, pts: CMTime, duration: CMTime) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: imageBuffer,
            formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(
            duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: imageBuffer,
            formatDescription: format, sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        if displayLayer.sampleBufferRenderer.status == .failed {
            displayLayer.sampleBufferRenderer.flush()
        }
        displayLayer.sampleBufferRenderer.enqueue(sampleBuffer)
    }
}

extension GoProPreviewManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            central.scanForPeripherals(
                withServices: [CBUUID(string: "FEA6")], options: nil)
        } else {
            status = "藍牙未開，請開藍牙再試"
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        self.peripheral = peripheral
        peripheral.delegate = self
        central.stopScan()
        status = "搵到 GoPro，藍牙連接喚醒中…"
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        status = "GoPro 已喚醒。連佢 Wi-Fi 後㩒「開預覽」"
        peripheral.discoverServices(nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // 寫 Wi-Fi AP 開啟指令（Open GoPro 相容 characteristic GP-0072 若存在）
        for characteristic in service.characteristics ?? []
        where characteristic.uuid.uuidString.hasSuffix("0072") {
            let command = Data([0x03, 0x17, 0x01, 0x01])
            peripheral.writeValue(command, for: characteristic, type: .withResponse)
        }
    }
}

/// GoPro 全屏橫式主畫面：ReplayKit 擷取成個畫面，文太 PiP 疊喺上面。
struct GoProPreviewView: UIViewRepresentable {
    let manager: GoProPreviewManager
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        manager.displayLayer.frame = view.bounds
        manager.displayLayer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(manager.displayLayer)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        manager.displayLayer.frame = uiView.bounds
    }
}
