// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct DeviceListView: View {
    @ObservedObject var store = HostStore.shared
    @ObservedObject var session: StreamSessionManager

    @State private var scanning = false
    @State private var scanError = ""
    @State private var showManualAdd = false
    @State private var manualAddress = ""
    @State private var manualPort = "47989"
    @State private var manualMode: ManualAddKind = .lanOrTailscale
    @State private var wssUrlInput = ""
    @State private var wssTokenInput = ""
    @State private var selectedHostForDetail: HostRecord?

    enum ManualAddKind: String, CaseIterable, Identifiable {
        case lanOrTailscale = "IPv4 / Tailscale 探索"
        case wssTunnel = "Cloudflare / WSS 公網隧道"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationView {
            List {
                if !scanError.isEmpty {
                    Section {
                        Text(scanError)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }

                let pairedHosts = store.hosts.filter { $0.paired }
                let nearbyUnpaired = store.hosts.filter { !$0.paired && $0.isOnlineOnLan }

                if !pairedHosts.isEmpty {
                    Section("我的已配對電腦（支援區網與遠端）") {
                        ForEach(pairedHosts) { host in
                            hostRow(host)
                        }
                    }
                }

                Section("附近發現的電腦（同一區網）") {
                    if nearbyUnpaired.isEmpty {
                        HStack {
                            Text(scanning ? "正在掃描區域網路…" : "未發現新電腦，可點右上角 + 手動連線")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    } else {
                        ForEach(nearbyUnpaired) { host in
                            hostRow(host)
                        }
                    }
                }
            }
            .navigationTitle("FlashLink")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        Task { await refreshDiscovery() }
                    } label: {
                        if scanning {
                            ProgressView()
                        } else {
                            Label("重新掃描", systemImage: "arrow.clockwise")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showManualAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $selectedHostForDetail) { host in
                HostDetailView(session: session, host: host)
            }
            .sheet(isPresented: $showManualAdd) {
                manualAddSheet
            }
            .task {
                await refreshDiscovery()
            }
        }
        .navigationViewStyle(.stack)
    }

    private func hostRow(_ host: HostRecord) -> some View {
        HStack(spacing: 12) {
            Button {
                session.connect(host: host)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(store.settings.theme.accentColor.opacity(0.16))
                            .frame(width: 46, height: 46)
                        Image(systemName: host.isOnlineOnLan ? "desktopcomputer" : "globe")
                            .font(.title3)
                            .foregroundColor(store.settings.theme.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(host.name)
                                .font(.headline)
                                .foregroundColor(.primary)
                            if host.isOnlineOnLan {
                                Text("區網在線")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.18))
                                    .foregroundColor(.green)
                                    .clipShape(Capsule())
                            } else if host.paired {
                                Text("可遠端")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.18))
                                    .foregroundColor(.blue)
                                    .clipShape(Capsule())
                            }
                        }
                        Text(subtitle(for: host))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Button {
                selectedHostForDetail = host
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundColor(.secondary)
                    .padding(8)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private func subtitle(for host: HostRecord) -> String {
        var parts: [String] = []
        if !host.lanAddress.isEmpty { parts.append("LAN: \(host.lanAddress)") }
        if !host.directAddress.isEmpty { parts.append("遠端: \(host.directAddress)") }
        if !host.wssTunnelUrl.isEmpty { parts.append("WSS 已設定") }
        if !host.lastRouteLabel.isEmpty { parts.append("上次: \(host.lastRouteLabel)") }
        return parts.isEmpty ? "點擊連線進入 Windows 桌面" : parts.joined(separator: " · ")
    }

    private var manualAddSheet: some View {
        NavigationView {
            Form {
                Picker("連線方式", selection: $manualMode) {
                    ForEach(ManualAddKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                if manualMode == .lanOrTailscale {
                    Section("輸入電腦 IPv4（支援區網或 Tailscale 100.x.y.z）") {
                        TextField("例如 192.168.1.50 或 100.88.12.3", text: $manualAddress)
                            .keyboardType(.asciiCapable)
                            .autocapitalization(.none)
                        TextField("串流基準埠（預設 47989）", text: $manualPort)
                            .keyboardType(.numberPad)
                    }
                    Section {
                        Button("探索並連線") {
                            showManualAdd = false
                            Task { await probeAndAddManual() }
                        }
                        .disabled(manualAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } else {
                    Section("Cloudflare / WSS 公網隧道") {
                        TextField("https://xxxx.trycloudflare.com 或 wss://...", text: $wssUrlInput)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                        TextField("存取令牌（選填，對應 Windows 橋接器）", text: $wssTokenInput)
                            .autocapitalization(.none)
                    }
                    Section {
                        Button("透過 WSS 隧道探索並配對") {
                            showManualAdd = false
                            Task { await connectViaWssManual() }
                        }
                        .disabled(wssUrlInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationTitle("手動新增電腦")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showManualAdd = false }
                }
            }
        }
    }

    private func refreshDiscovery() async {
        scanning = true
        scanError = ""
        defer { scanning = false }

        for idx in store.hosts.indices {
            store.hosts[idx].isOnlineOnLan = false
        }
        do {
            let found = try await LanDiscovery.scan(timeoutMs: 1400)
            for item in found {
                let rec = HostRecord(
                    id: item.id,
                    name: item.name,
                    lanAddress: item.address,
                    basePort: item.basePort,
                    isOnlineOnLan: true
                )
                store.upsertHost(rec)
            }
        } catch {
            scanError = error.localizedDescription
        }
    }

    private func probeAndAddManual() async {
        let addr = manualAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(manualPort) ?? 47989
        scanning = true
        scanError = ""
        defer { scanning = false }

        do {
            let found = try await LanDiscovery.scan(targetAddress: addr, timeoutMs: 1800)
            if let item = found.first {
                let isTailscale = addr.hasPrefix("100.")
                var rec = HostRecord(
                    id: item.id,
                    name: item.name,
                    lanAddress: isTailscale ? "" : item.address,
                    directAddress: isTailscale ? addr : "",
                    basePort: item.basePort,
                    directPort: port,
                    remoteMode: isTailscale ? .directIpOrTailscale : .autoLanThenWan,
                    isOnlineOnLan: !isTailscale
                )
                store.upsertHost(rec)
                if let saved = store.hosts.first(where: { $0.id == rec.id }) {
                    rec = saved
                }
                session.connect(host: rec)
            } else {
                scanError = "在 \(addr) 未收到 FlashLink 主機回應，請確認 Windows 端已啟動且防火牆已放行 UDP 47980。"
            }
        } catch {
            scanError = error.localizedDescription
        }
    }

    private func connectViaWssManual() async {
        let url = wssUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = wssTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let bridge = WssTunnelBridge(tunnelUrl: url, accessToken: token, basePort: 47989)
        do {
            let ep = try await bridge.start()
            let http = MoonlightHttpClient(
                host: ep.host,
                basePort: ep.basePort,
                uniqueId: store.uniqueId,
                serverCertSha256: "",
                clientCertPem: store.clientCertPem,
                clientKeyPem: store.clientKeyPem
            )
            let (_, info) = try await http.getHttpServerInfo()
            bridge.stop()
            let rec = HostRecord(
                id: info.uuid.isEmpty ? UUID().uuidString : info.uuid,
                name: info.hostName.isEmpty ? "遠端電腦 (WSS)" : info.hostName,
                basePort: 47989,
                wssTunnelUrl: url,
                wssAccessToken: token,
                remoteMode: .wssTunnel
            )
            store.upsertHost(rec)
            session.connect(host: rec)
        } catch {
            bridge.stop()
            scanError = error.localizedDescription
        }
    }
}
