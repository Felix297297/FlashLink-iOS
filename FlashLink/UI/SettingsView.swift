// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store = HostStore.shared

    var body: some View {
        NavigationView {
            Form {
                Section("畫質與編碼") {
                    Picker("預設解析度", selection: $store.settings.resolution) {
                        ForEach(ResolutionPreset.allCases) { r in
                            Text(r.label).tag(r)
                        }
                    }
                    Picker("預設幀率", selection: $store.settings.fps) {
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                        Text("90 FPS").tag(90)
                        Text("120 FPS (ProMotion)").tag(120)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("預設碼率")
                            Spacer()
                            Text("\(store.settings.bitrateKbps / 1000) Mbps")
                                .foregroundColor(.secondary)
                        }
                        Slider(value: Binding(
                            get: { Double(store.settings.bitrateKbps) },
                            set: { store.settings.bitrateKbps = Int($0) }
                        ), in: 2000...100000, step: 2000)
                    }
                    Toggle("優先使用 HEVC (H.265) 硬體解碼", isOn: $store.settings.preferHevc)
                    Toggle("串流時顯示即時延遲與幀率浮窗", isOn: $store.settings.showStatsHud)
                }

                Section("聲音播放與斷開策略") {
                    Picker("預設播放位置", selection: $store.settings.audioRoute) {
                        ForEach(AudioRouteMode.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    Picker("僅手機播放斷開後", selection: $store.settings.audioAfter) {
                        ForEach(AudioAfterDisconnect.allCases) { a in
                            Text(a.label).tag(a)
                        }
                    }
                }

                Section("觸控預設") {
                    Picker("觸控模式", selection: $store.settings.touchMode) {
                        ForEach(TouchControlMode.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("觸控板靈敏度")
                            Spacer()
                            Text(String(format: "%.1f×", store.settings.trackpadSensitivity))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $store.settings.trackpadSensitivity, in: 0.3...6.0, step: 0.1)
                    }
                    Toggle("直接觸控時顯示滑鼠指標", isOn: $store.settings.showSystemCursor)
                }

                Section("外觀主題") {
                    Picker("主題色", selection: $store.settings.theme) {
                        ForEach(ThemePreset.allCases) { t in
                            Text(t.label).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("本機身份憑證") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Client SHA-256 指紋")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(store.clientFingerprint)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("播放設定")
            .onChange(of: store.settings) { _ in
                store.saveSettings()
            }
        }
        .navigationViewStyle(.stack)
    }
}
