import ReplayKit
import SwiftUI

struct ContentView: View {
    @State private var settings = SharedStore.load()
    @State private var muteState = SharedStore.loadMuteState()
    @State private var streamKey = ""
    @AppStorage("liveTitle") private var liveTitle = "開工啦！香港街景的士直播 | Let's Go! Hong Kong Taxi Street View LIVE"
    @AppStorage("liveDescription") private var liveDescription = """
    🚕 開工啦！跟住天然一齊坐的士遊香港！
    香港街景實時直播：大街小巷、霓虹燈、海港夜景，全部第一身視角。
    無論你係香港人懷緬家鄉，定係外國朋友想睇真實香港，歡迎入嚟一齊吹水！

    🚕 Let's go! Ride along with Tim Yin in a Hong Kong taxi!
    Live street view of Hong Kong in real time — busy streets, neon lights, harbour views, all from the driver's seat.
    Whether you're from Hong Kong missing home, or curious about the real Hong Kong, come join the ride and chat!

    📍 香港 Hong Kong
    🚖 大黃蜂的士 Bumblebee Taxi
    💬 歡迎留言講你想去邊區！Tell me where you'd like to go!

    #HongKong #香港 #的士 #Taxi #StreetView #街景 #直播 #Live #HongKongTaxi #POV
    """
    @AppStorage("liveTags") private var liveTags = "香港直播, 香港街景, 的士直播, 香港的士, 街景直播, 香港夜景, Hong Kong live, Hong Kong street view, Hong Kong taxi, taxi driver POV, Hong Kong streets, Hong Kong night, live stream Hong Kong, taxi live, Hong Kong tour, virtual tour Hong Kong"
    @State private var privacy = YouTubePrivacy.unlisted
    @StateObject private var youtube = YouTubeAccountService()
    @StateObject private var camera = CameraPiPManager()
    @StateObject private var gopro = GoProPreviewManager()
    @State private var showGoPro = false
    @AppStorage("goproSSID") private var goproSSID = ""
    @AppStorage("goproPassword") private var goproPassword = ""
    @State private var liveState = "未準備"
    @State private var isPreparing = false
    @State private var prepareError: String?
    @State private var preparedBroadcastID: String?
    @State private var preparedStreamID: String?
    @State private var goLiveConfirmed = false
    @State private var goLiveMessage: String?
    @State private var isEnsuringLive = false
    @State private var lastGoLiveAttempt: Date?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Live King")
                            .font(.headline)
                        Spacer()
                        Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("YouTube 帳號") {
                    if let channelTitle = youtube.channelTitle {
                        Label(channelTitle, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("登出", role: .destructive) {
                            youtube.signOut()
                        }
                    } else {
                        Button {
                            youtube.signIn()
                        } label: {
                            Label(
                                youtube.isSigningIn ? "登入中…" : "登入 YouTube",
                                systemImage: "play.rectangle.fill"
                            )
                        }
                        .disabled(youtube.isSigningIn)
                    }
                    if let errorMessage = youtube.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Text("登入後 App 會自動建立直播，唔使手動複製串流金鑰。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("直播設定") {
                    TextField("直播標題", text: $liveTitle)
                    VStack(alignment: .leading) {
                        Text("直播簡介")
                        TextEditor(text: $liveDescription)
                            .frame(minHeight: 140)
                    }
                    VStack(alignment: .leading) {
                        Text("標籤（逗號分隔）")
                        TextEditor(text: $liveTags)
                            .frame(minHeight: 70)
                            .autocorrectionDisabled()
                    }
                    Picker("公開程度", selection: $privacy) {
                        ForEach(YouTubePrivacy.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                }

                Section("進階後備") {
                    DisclosureGroup("手動串流金鑰") {
                        SecureField("串流金鑰", text: $streamKey)
                            .textContentType(.password)
                            .autocorrectionDisabled()
                        Text("只喺唔用 YouTube 登入時先需要。金鑰只作一次性推流，唔會長期保存。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("畫面") {
                    Text("直播畫面方向")
                    Picker("直播畫面方向", selection: $settings.orientation) {
                        ForEach(LiveOrientation.allCases) { orientation in
                            Text(orientation.title).tag(orientation)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("鏡頭小窗方向")
                    Picker("鏡頭小窗方向", selection: Binding(
                        get: { settings.pipOrientation ?? .portrait },
                        set: { settings.pipOrientation = $0 })) {
                        ForEach(LiveOrientation.allCases) { orientation in
                            Text(orientation.title).tag(orientation)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("兩個方向分開揀，唔跟系統：直播揀橫式出橫畫面，小窗可以獨立揀直式或者橫式。")
                        .font(.footnote).foregroundStyle(.secondary)

                    Toggle("鏡頭小畫面", isOn: $settings.cameraOverlayEnabled)

                    Toggle("口部追蹤：聲音開口", isOn: $camera.motionCapture.voiceEnabled)

                    Picker("小窗模式", selection: $camera.vtuberMode) {
                        ForEach(VTuberMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    if settings.cameraOverlayEnabled {
                        // 預覽框比例要同小窗方向一致：PiP 窗形跟源頭 view 比例走，
                        // 全闊矮框會令直式小窗右邊留黑、橫式變21:9。
                        CameraPreviewView(manager: camera)
                            .frame(width: (settings.pipOrientation ?? .portrait) == .landscape ? 240 : 144,
                                   height: (settings.pipOrientation ?? .portrait) == .landscape ? 135 : 180)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .frame(maxWidth: .infinity)
                        Button {
                            camera.startPiP()
                        } label: {
                            Label(
                                camera.isPiPActive ? "鏡頭小窗已彈出" : "彈出鏡頭小窗",
                                systemImage: "pip.enter")
                        }
                        .disabled(!camera.isRunning || camera.isPiPActive)
                        Button {
                            camera.switchCamera()
                        } label: {
                            Label(
                                camera.cameraPosition == .front
                                    ? "切換去後鏡頭" : "切換去前鏡頭",
                                systemImage: "camera.rotate")
                        }
                        .disabled(!camera.isRunning || camera.isSwitchingCamera)
                        if let cameraError = camera.errorMessage {
                            Text(cameraError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        Text("開始直播前先開鏡頭小窗，之後切去其他 App，小窗會浮喺畫面上面並入直播；小窗可拖動同捏放縮放。前／後鏡頭喺呢度切換，直播途中㩒都得，唔使停；切咗去其他 App 就要返入嚟先切到。開其他用鏡頭嘅 App（例如相機、視像通話）時小窗可能會暫停。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Picker("畫質", selection: Binding(
                        get: { settings.videoQuality ?? .hd720 },
                        set: { settings.videoQuality = $0 })) {
                        ForEach(VideoQuality.allCases) { quality in
                            Text(quality.rawValue).tag(quality)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("1080p 要上載速度快先穩，揸車用流動網絡建議 720p；Wi-Fi 或者訊號好先開 1080p，碼率建議調到 8–12 Mbps。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Stepper(
                        "影片碼率：\(settings.videoBitrateMbps) Mbps",
                        value: $settings.videoBitrateMbps,
                        in: 3...12
                    )
                }

                Section("聲音") {
                    Picker("收音模式", selection: $settings.audioMode) {
                        ForEach(AudioMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    if settings.audioMode != .microphoneOnly {
                        VStack(alignment: .leading) {
                            Text("App 聲音")
                            Slider(value: $settings.appAudioVolume, in: 0...1)
                        }
                    }

                    if settings.audioMode != .appOnly {
                        VStack(alignment: .leading) {
                            Text("咪高峰")
                            Slider(value: $settings.microphoneVolume, in: 0...1)
                        }
                    }

                    Text("直播中可以用畫面底部浮動聲音 bar 一㩒靜音，即時生效，唔使停直播。切去其他 App 時，㩒鏡頭小窗嘅暫停掣等於全部靜音，㩒播放開返聲。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("GoPro HERO7 預覽") {
                    TextField("GoPro Wi-Fi 名 (SSID)", text: $goproSSID)
                        .autocorrectionDisabled()
                    SecureField("GoPro Wi-Fi 密碼", text: $goproPassword)
                    Button { gopro.wakeViaBluetooth() } label: {
                        Label("藍牙喚醒 GoPro", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    Button {
                        if !goproSSID.isEmpty && !goproPassword.isEmpty {
                            gopro.joinWiFi(ssid: goproSSID, password: goproPassword)
                        } else {
                            gopro.startPreview()
                        }
                        showGoPro = true
                    } label: {
                        Label("開 GoPro 預覽（橫式主畫面）", systemImage: "video.fill")
                    }
                    Text(gopro.status).font(.footnote).foregroundStyle(.secondary)
                    if !gopro.streamInfo.isEmpty {
                        Text(gopro.streamInfo).font(.footnote).foregroundStyle(.green)
                    }
                    Text("唔使開 GoPro App。手機連 GoPro Wi-Fi 後冇互聯網，直播推流靠流動數據：請開流動數據同「Wi-Fi 輔助」。預覽畫質已盡推，實際解像/碼率會顯示喺上面。開預覽前先彈出文太小窗，預覽全屏橫式，文太疊喺上面入直播。")
                        .font(.footnote).foregroundStyle(.orange)
                }

                Section("開始直播") {
                    LabeledContent("狀態", value: liveState)
                    if let prepareError {
                        Text(prepareError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if let goLiveMessage {
                        Text(goLiveMessage)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    Button {
                        Task { await prepareLive() }
                    } label: {
                        Label(isPreparing ? "準備中…" : "準備直播", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .disabled(isPreparing || (!youtube.isSignedIn && streamKey.isEmpty))
                    BroadcastPickerView()
                        .frame(height: 52)
                    Text("先㩒「準備直播」，再㩒上面按鈕揀「Live King」開始廣播。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if preparedBroadcastID != nil {
                        Button("結束直播", role: .destructive) {
                            Task { await endLive() }
                        }
                    }
                }
            }
            .navigationTitle("Live King")
            .fullScreenCover(isPresented: $showGoPro) {
                ZStack(alignment: .topTrailing) {
                    GoProPreviewView(manager: gopro).ignoresSafeArea()
                    VStack(alignment: .trailing, spacing: 8) {
                        Button("關閉預覽") { gopro.stop(); showGoPro = false }
                            .padding(10).background(.black.opacity(0.55), in: Capsule())
                            .foregroundStyle(.white)
                        Text(gopro.streamInfo)
                            .font(.caption).padding(6)
                            .background(.black.opacity(0.55), in: Capsule())
                            .foregroundStyle(.white)
                    }.padding()
                }
            }
            .safeAreaInset(edge: .bottom) {
                muteBar
            }
            .task {
                await youtube.restoreSession()
                refreshStatus()
                camera.streamOrientation = settings.pipOrientation ?? .portrait
                if settings.cameraOverlayEnabled { camera.start() }
            }
            .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
                refreshStatus()
            }
            .onChange(of: scenePhase) { _, phase in
                // 切去其他 App 時主 App 會被系統暫停，返嚟即刻補做 go-live 確認。
                if phase == .active {
                    lastGoLiveAttempt = nil
                    refreshStatus()
                }
            }
            .onChange(of: settings.orientation) { _, _ in save() }
            .onChange(of: settings.pipOrientation) { _, new in save(); camera.streamOrientation = new ?? .portrait }
            .onChange(of: settings.audioMode) { _, _ in save() }
            .onChange(of: settings.cameraOverlayEnabled) { _, enabled in
                save()
                if enabled { camera.start() } else { camera.stop() }
            }
            .onChange(of: settings.videoBitrateMbps) { _, _ in save() }
            .onChange(of: settings.appAudioVolume) { _, _ in save() }
            .onChange(of: settings.microphoneVolume) { _, _ in save() }
        }
    }

    /// 底部浮動聲音 bar：永遠黐喺畫面底，直播中一㩒即時靜音／開聲。
    private var muteBar: some View {
        HStack(spacing: 10) {
            muteButton(
                title: "全部靜音",
                systemImage: muteState.allMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                isMuted: muteState.allMuted
            ) {
                var newState = muteState
                let target = !muteState.allMuted
                newState.microphoneMuted = target
                newState.appAudioMuted = target
                applyMuteState(newState)
            }
            muteButton(
                title: "咪靜音",
                systemImage: muteState.microphoneMuted ? "mic.slash.fill" : "mic.fill",
                isMuted: muteState.microphoneMuted
            ) {
                var newState = muteState
                newState.microphoneMuted.toggle()
                applyMuteState(newState)
            }
            muteButton(
                title: "App聲靜音",
                systemImage: muteState.appAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                isMuted: muteState.appAudioMuted
            ) {
                var newState = muteState
                newState.appAudioMuted.toggle()
                applyMuteState(newState)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func muteButton(
        title: String,
        systemImage: String,
        isMuted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.title3)
                Text(title)
                    .font(.caption)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(isMuted ? Color.white : Color.primary)
            .background(
                isMuted ? Color.red : Color.secondary.opacity(0.15),
                in: RoundedRectangle(cornerRadius: 10)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isMuted ? "\(title)，已靜音，㩒一下開返聲" : "\(title)，㩒一下靜音")
    }

    private func applyMuteState(_ newState: MuteState) {
        muteState = newState
        SharedStore.saveMuteState(newState)
        camera.syncMuteState(newState)
    }

    private func save() {
        SharedStore.save(settings)
    }

    private func prepareLive() async {
        isPreparing = true
        prepareError = nil
        save()
        do {
            let pending: PendingStream
            if youtube.isSignedIn {
                pending = try await youtube.createLive(
                    title: liveTitle, description: liveDescription,
                    tags: liveTags, privacy: privacy)
            } else {
                pending = PendingStream(
                    ingestURL: "rtmps://a.rtmps.youtube.com/live2",
                    streamName: streamKey.trimmingCharacters(in: .whitespacesAndNewlines),
                    broadcastID: nil,
                    createdAt: Date())
            }
            guard SharedStore.savePending(pending) else {
                throw NSError(domain: "TianRanLive", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "寫唔入共享容器，廣播擴充讀唔到推流設定。請刪走舊版，再用 iLoader 重新安裝新版後再試。"])
            }
            preparedBroadcastID = pending.broadcastID
            preparedStreamID = pending.streamID
            goLiveConfirmed = false
            goLiveMessage = pending.metadataWarning
            lastGoLiveAttempt = nil
            liveState = "已準備，可以開始廣播"
            SharedStore.saveStatus(BroadcastStatus(state: "prepared", message: nil, updatedAt: Date()))
        } catch {
            prepareError = (error as? LocalizedError)?.errorDescription ?? "準備直播失敗，請再試一次。"
            liveState = "錯誤"
        }
        isPreparing = false
    }

    private func endLive() async {
        if let preparedBroadcastID {
            await youtube.completeLive(broadcastID: preparedBroadcastID)
        }
        SharedStore.clearPending()
        preparedBroadcastID = nil
        preparedStreamID = nil
        goLiveConfirmed = false
        goLiveMessage = nil
        liveState = "已結束"
    }

    private func refreshStatus() {
        // PiP 暫停掣或者廣播結束重置咗靜音狀態時，同步返底部 bar。
        let storedMuteState = SharedStore.loadMuteState()
        if storedMuteState != muteState {
            muteState = storedMuteState
            camera.syncMuteState(storedMuteState)
        }
        // App 被殺後重開都攞得返未完嘅 broadcast，繼續確認 go-live。
        if preparedBroadcastID == nil, let pending = SharedStore.loadPending() {
            preparedBroadcastID = pending.broadcastID
            preparedStreamID = pending.streamID
        }
        guard let status = SharedStore.loadStatus() else { return }
        switch status.state {
        case "prepared": if liveState == "未準備" { liveState = "已準備，可以開始廣播" }
        case "live":
            liveState = goLiveConfirmed ? "直播中（YouTube 已確認）" : "推流中，等待 YouTube 公開…"
            ensureGoLiveIfNeeded()
        case "paused": liveState = "已暫停"
        case "finished":
            if liveState.hasPrefix("直播中") || liveState.hasPrefix("推流中") || liveState == "已暫停" {
                liveState = "已結束"
                goLiveConfirmed = false
                goLiveMessage = nil
                if let preparedBroadcastID {
                    Task {
                        await youtube.completeLive(broadcastID: preparedBroadcastID)
                        self.preparedBroadcastID = nil
                        self.preparedStreamID = nil
                    }
                }
            }
        case "error": liveState = status.message ?? "錯誤"
        default: break
        }
    }

    /// Extension 開始推流後，主 App 主動 poll YouTube 並 transition 去 live，
    /// 避免 broadcast 停喺 ready/testing（只有台主睇到、觀眾睇唔到）。
    /// 每 3 秒 timer 觸發，內部節流約 6 秒一次；失敗自動再試，唔中斷推流。
    private func ensureGoLiveIfNeeded() {
        guard let preparedBroadcastID, !goLiveConfirmed, !isEnsuringLive else { return }
        if let lastGoLiveAttempt, Date().timeIntervalSince(lastGoLiveAttempt) < 6 { return }
        isEnsuringLive = true
        lastGoLiveAttempt = Date()
        let streamID = preparedStreamID
        Task {
            let result = await youtube.ensureLive(broadcastID: preparedBroadcastID, streamID: streamID)
            isEnsuringLive = false
            // 期間用戶已結束/換咗另一場就唔好覆蓋狀態。
            guard self.preparedBroadcastID == preparedBroadcastID else { return }
            switch result {
            case .live:
                goLiveConfirmed = true
                goLiveMessage = nil
                liveState = "直播中（YouTube 已確認）"
            case .waiting(let message):
                goLiveMessage = message
            case .failed(let message):
                goLiveMessage = message
            }
        }
    }
}

private struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(
            frame: CGRect(x: 0, y: 0, width: 240, height: 52)
        )
        picker.preferredExtension = "com.tim14466015.tianranlive.broadcast"
        picker.showsMicrophoneButton = true
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
