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
    @State private var selectedHostForFiles: HostRecord?

    @State private var showAddGame = false
    @State private var newGameName = ""
    @State private var newGameKind: GameLauncherKind = .steamAppId
    @State private var newGameTarget = ""

    enum ManualAddKind: String, CaseIterable, Identifiable {
        case lanOrTailscale = "IPv4 / Tailscale"
        case wssTunnel = "Cloudflare / WSS"
        var id: String { rawValue }
    }

    private var accent: Color { store.settings.theme.accentColor }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !scanError.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .foregroundColor(accent)
                            Text(scanError)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(UIColor.secondarySystemBackground))
                        .cornerRadius(14)
                    }

                    let pairedHosts = store.hosts.filter { $0.paired }
                    let nearbyUnpaired = store.hosts.filter { !$0.paired && $0.isOnlineOnLan }

                    if !pairedHosts.isEmpty {
                        sectionHeader("我的電腦", subtitle: "點擊卡片即連 · 支援區網與遠端")
                        ForEach(pairedHosts) { host in
                            pairedHostCard(host)
                        }
                    }

                    // One-Click Game & Steam Launcher Section
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            sectionHeader("🎮 一鍵開 Game / Steam", subtitle: "自動連線並啟動遊戲")
                            Spacer()
                            Button {
                                showAddGame = true
                            } label: {
                                Label("新增", systemImage: "plus.circle.fill")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(accent.opacity(0.16))
                                    .foregroundColor(accent)
                                    .clipShape(Capsule())
                            }
                        }

                        let defaultHost = pairedHosts.first(where: { $0.isOnlineOnLan }) ?? pairedHosts.first
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(store.games) { game in
                                gameLauncherCard(game, host: defaultHost)
                            }
                        }
                    }

                    // Nearby unpaired hosts
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader("附近發現的電腦", subtitle: "同一 Wi-Fi 區網")
                        if nearbyUnpaired.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: scanning ? "dot.radiowaves.left.and.right" : "wifi")
                                    .foregroundColor(.secondary)
                                Text(scanning ? "正在掃描區域網路…" : "未發現新電腦，點右上角 + 可手動輸入 IP / Tailscale")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(UIColor.secondarySystemBackground))
                            .cornerRadius(16)
                        } else {
                            ForEach(nearbyUnpaired) { host in
                                pairedHostCard(host)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("FlashLink")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        Task { await refreshDiscovery() }
                    } label: {
                        if scanning {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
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
            .sheet(item: $selectedHostForFiles) { host in
                FileTransferView(host: host)
            }
            .sheet(isPresented: $showManualAdd) {
                manualAddSheet
            }
            .sheet(isPresented: $showAddGame) {
                addGameSheet
            }
            .task {
                await refreshDiscovery()
            }
        }
        .navigationViewStyle(.stack)
    }

    private func sectionHeader(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func pairedHostCard(_ host: HostRecord) -> some View {
        VStack(spacing: 0) {
            // Soft gradient hero header inspired by FlashLink cover card
            ZStack(alignment: .topTrailing) {
                LinearGradient(
                    colors: [
                        accent.opacity(0.85),
                        Color(red: 0.25, green: 0.36, blue: 0.68).opacity(0.85)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(height: 92)
                .overlay(
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(0.22))
                                .frame(width: 52, height: 52)
                            Image(systemName: host.isOnlineOnLan ? "desktopcomputer" : "globe.asia.australia.fill")
                                .font(.title2)
                                .foregroundColor(.white)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(host.name)
                                .font(.title3.bold())
                                .foregroundColor(.white)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(host.isOnlineOnLan ? Color.green : Color.cyan)
                                    .frame(width: 8, height: 8)
                                Text(host.isOnlineOnLan ? "區網在線 · 低延遲直連" : (host.paired ? "已配對 · 支援遠端連線" : "可配對"))
                                    .font(.caption.bold())
                                    .foregroundColor(.white.opacity(0.92))
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                )

                Button {
                    selectedHostForDetail = host
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.black.opacity(0.24))
                        .clipShape(Circle())
                }
                .padding(12)
            }

            // Bottom action bar
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(subtitle(for: host))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if host.paired {
                    Button {
                        selectedHostForFiles = host
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                            Text("傳檔案")
                        }
                        .font(.subheadline.bold())
                        .foregroundColor(accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(accent.opacity(0.14))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    session.connect(host: host)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill")
                        Text(host.paired ? "進入桌面" : "立即配對")
                    }
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(accent)
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(UIColor.secondarySystemGroupedBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)
        .onTapGesture {
            session.connect(host: host)
        }
    }

    private func gameLauncherCard(_ game: GameLauncherItem, host: HostRecord?) -> some View {
        Button {
            if let host {
                session.connect(host: host, launchGame: game)
            } else {
                scanError = "請先配對一部 Windows 電腦，再使用一鍵開 Game。"
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: game.icon)
                        .font(.title3)
                        .foregroundColor(accent)
                        .frame(width: 34, height: 34)
                        .background(accent.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Spacer()
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Text(game.name)
                    .font(.subheadline.bold())
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(game.kind.label)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(UIColor.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("刪除此捷徑", role: .destructive) {
                store.games.removeAll { $0.id == game.id }
                store.saveGames()
            }
        }
    }

    private var addGameSheet: some View {
        NavigationView {
            Form {
                Section("遊戲名稱與類型") {
                    TextField("例如：艾爾登法環 / 某款 Galgame", text: $newGameName)
                    Picker("啟動方式", selection: $newGameKind) {
                        ForEach(GameLauncherKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                }
                Section(newGameKind == .steamAppId ? "Steam AppID（商店網址入面嘅數字）" : (newGameKind == .exePath ? "Windows 完整 .exe 路徑" : "Steam URI")) {
                    TextField(
                        newGameKind == .steamAppId ? "例如 1245620" :
                            (newGameKind == .exePath ? "例如 D:\\Games\\MyGame\\game.exe" : "steam://open/bigpicture"),
                        text: $newGameTarget
                    )
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                }
                Section {
                    Button("儲存遊戲捷徑") {
                        let name = newGameName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let target = newGameTarget.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !target.isEmpty else { return }
                        let icon = newGameKind == .exePath ? "app.badge.fill" : "gamecontroller.fill"
                        store.games.append(GameLauncherItem(name: name, kind: newGameKind, target: target, icon: icon))
                        store.saveGames()
                        newGameName = ""
                        newGameTarget = ""
                        showAddGame = false
                    }
                    .disabled(newGameName.trimmingCharacters(in: .whitespaces).isEmpty || newGameTarget.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("新增一鍵開 Game")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showAddGame = false }
                }
            }
        }
    }

    private func subtitle(for host: HostRecord) -> String {
        var parts: [String] = []
        if !host.lanAddress.isEmpty { parts.append("LAN: \(host.lanAddress)") }
        if !host.directAddress.isEmpty { parts.append("遠端: \(host.directAddress)") }
        if !host.wssTunnelUrl.isEmpty { parts.append("WSS 隧道") }
        if !host.lastRouteLabel.isEmpty { parts.append(host.lastRouteLabel) }
        return parts.isEmpty ? "點擊即可進入 Windows 桌面" : parts.joined(separator: " · ")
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
            if store.hosts.contains(where: { $0.paired }) {
                scanError = "目前使用行動網路或非區網環境，可直接點擊已配對電腦進行遠端連線。"
            } else {
                scanError = error.localizedDescription
            }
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
