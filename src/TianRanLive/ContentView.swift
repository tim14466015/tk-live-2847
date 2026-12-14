import ReplayKit
import SwiftUI

struct ContentView: View {
    @State private var settings = SharedStore.load()
    @State private var streamKey = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("YouTube 直播") {
                    SecureField("串流金鑰", text: $streamKey)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                    Text("串流金鑰只會存入 iOS Keychain，唔好分享畀其他人。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("畫面") {
                    Picker("方向", selection: $settings.orientation) {
                        ForEach(LiveOrientation.allCases) { orientation in
                            Text(orientation.title).tag(orientation)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("鏡頭小畫面", isOn: $settings.cameraOverlayEnabled)

                    Stepper(
                        "影片碼率：\(settings.videoBitrateMbps) Mbps",
                        value: $settings.videoBitrateMbps,
                        in: 3...8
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
                }

                Section {
                    BroadcastPickerView()
                        .frame(height: 52)
                    Text("㩒上面按鈕後，揀「天然直播」並開始廣播。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("天然直播")
            .onChange(of: settings.orientation) { _, _ in save() }
            .onChange(of: settings.audioMode) { _, _ in save() }
            .onChange(of: settings.cameraOverlayEnabled) { _, _ in save() }
            .onChange(of: settings.videoBitrateMbps) { _, _ in save() }
            .onChange(of: settings.appAudioVolume) { _, _ in save() }
            .onChange(of: settings.microphoneVolume) { _, _ in save() }
        }
    }

    private func save() {
        SharedStore.save(settings)
    }
}

private struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(
            frame: CGRect(x: 0, y: 0, width: 240, height: 52)
        )
        picker.preferredExtension = "com.example.tianranlive.broadcast"
        picker.showsMicrophoneButton = true
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
