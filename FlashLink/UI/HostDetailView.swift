// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct HostDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store = HostStore.shared
    @ObservedObject var session: StreamSessionManager

    @State var host: HostRecord

    var body: some View {
        NavigationView {
            Form {
                Section("主機資訊") {
                    HStack {
                        Text("名稱")
                        Spacer()
                        Text(host.name).foregroundColor(.secondary)
                    }
                    HStack {
                        Text("憑證指紋")
                        Spacer()
                        Text(String(host.id.prefix(16)) + "…")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("配對狀態")
                        Spacer()
                        Text(host.paired ? "已配對" : "未配對")
                            .foregroundColor(host.paired ? .green : .orange)
                    }
                }

                Section("遠端連線模式") {
                    Picker("連線策略", selection: $host.remoteMode) {
                        ForEach(RemoteConnectionMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                }

                Section("指定 IP / Tailscale / DDNS 直連") {
                    TextField("例如 100.88.12.3 或 pc.example.org", text: $host.directAddress)
                        .keyboardType(.asciiCapable)
                        .autocapitalization(.none)
                    HStack {
                        Text("串流基準埠")
                        Spacer()
                        TextField("47989", value: $host.directPort, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section("Cloudflare / WSS 公網隧道") {
                    TextField("wss://xxxx.trycloudflare.com", text: $host.wssTunnelUrl)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                    TextField("存取令牌（選填）", text: $host.wssAccessToken)
                        .autocapitalization(.none)
                }

                Section("FlashLink 自建信令（選填）") {
                    Toggle("使用自建信令配置 (client.json)", isOn: $host.useCustomSignal)
                    if host.useCustomSignal {
                        TextEditor(text: $host.customSignalJson)
                            .font(.system(.caption, design: .monospaced))
                            .frame(height: 110)
                    }
                }

                Section("個人 TURN 中繼（選填，穿透嚴格 NAT 用）") {
                    Toggle("啟用個人 TURN 中繼", isOn: $host.turn.enabled)
                    if host.turn.enabled {
                        TextField("TURN 主機（例如 turn.example.org）", text: $host.turn.host)
                            .autocapitalization(.none)
                        HStack {
                            Text("埠號")
                            Spacer()
                            TextField("3478", value: $host.turn.port, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                        TextField("使用者名稱", text: $host.turn.username)
                            .autocapitalization(.none)
                        SecureField("密碼", text: $host.turn.password)
                        Toggle("始終使用此中繼（跳過 P2P 直連）", isOn: $host.turn.relayOnly)
                    }
                }

                Section {
                    Button("儲存並立即連線") {
                        store.updateHost(host)
                        dismiss()
                        session.connect(host: host)
                    }
                    Button("刪除此電腦記錄", role: .destructive) {
                        store.removeHost(id: host.id)
                        dismiss()
                    }
                }
            }
            .navigationTitle("進階連線設定")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        store.updateHost(host)
                        dismiss()
                    }
                }
            }
        }
    }
}
