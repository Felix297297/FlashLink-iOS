// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

@main
struct FlashLinkApp: App {
    @StateObject private var store = HostStore.shared
    @StateObject private var session = StreamSessionManager()

    var body: some Scene {
        WindowGroup {
            ZStack {
                if case .streaming = session.phase {
                    StreamPlayerScreen(session: session)
                } else {
                    TabView {
                        DeviceListView(session: session)
                            .tabItem {
                                Label("我的設備", systemImage: "desktopcomputer")
                            }
                        SettingsView()
                            .tabItem {
                                Label("播放設定", systemImage: "gearshape")
                            }
                    }
                    .tint(store.settings.theme.accentColor)
                    .overlay(connectionOverlay)
                }
            }
        }
    }

    @ViewBuilder
    private var connectionOverlay: some View {
        switch session.phase {
        case .idle, .streaming:
            EmptyView()
        case .connecting(let msg), .reconnecting(let msg):
            modalCard(title: "正在連線電腦", detail: msg, code: nil, isError: false)
        case .pairing(let code):
            modalCard(
                title: "請核對電腦上的確認碼",
                detail: "請確認電腦彈出的驗證碼與下方完全一致，並在 Windows 點擊「允許連接」。",
                code: code,
                isError: false
            )
        case .failed(let err):
            modalCard(title: "連線未完成", detail: err, code: nil, isError: true)
        }
    }

    private func modalCard(title: String, detail: String, code: String?, isError: Bool) -> some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 16) {
                if !isError {
                    ProgressView()
                        .scaleEffect(1.2)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                }
                Text(title)
                    .font(.headline)
                if let code {
                    Text(code)
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(store.settings.theme.accentColor.opacity(0.15))
                        .cornerRadius(10)
                }
                Text(detail)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                Button(isError ? "關閉" : "取消連線") {
                    session.disconnect()
                }
                .buttonStyle(.borderedProminent)
                .tint(isError ? .gray : store.settings.theme.accentColor)
            }
            .padding(24)
            .frame(maxWidth: 340)
            .background(Color(UIColor.secondarySystemBackground))
            .cornerRadius(18)
            .shadow(radius: 20)
            .padding(24)
        }
    }
}
