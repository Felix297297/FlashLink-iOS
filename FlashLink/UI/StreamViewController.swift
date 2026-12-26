// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

struct StreamPlayerScreen: View {
    @ObservedObject var session: StreamSessionManager
    @ObservedObject var store = HostStore.shared

    enum ControlTab: String, CaseIterable, Identifiable {
        case quick = "快捷"
        case games = "開 Game"
        case quality = "畫質聲音"
        case display = "防窺螢幕"
        var id: String { rawValue }
    }

    @State private var showControlCenter = false
    @State private var activeTab: ControlTab = .quick
    @State private var toastMessage: String?
    @State private var showTextInput = false
    @State private var imeText = ""
    @State private var showShortcutEditor = false
    @State private var newShortcutLabel = ""
    @State private var newShortcutVk: UInt16 = 0x20
    @State private var newShortcutCtrl = false
    @State private var newShortcutAlt = false
    @State private var newShortcutShift = false
    @State private var showAddGame = false
    @State private var showFileTransfer = false
    @State private var newGameName = ""
    @State private var newGameKind: GameLauncherKind = .steamAppId
    @State private var newGameTarget = ""
    @State private var toggleKeyboardToken = 0
    @State private var resetZoomToken = 0
    @State private var editGamepadToken = 0

    private var accent: Color { store.settings.theme.accentColor }

    var body: some View {
        ZStack {
            StreamViewControllerWrapper(
                session: session,
                store: store,
                toggleKeyboardToken: toggleKeyboardToken,
                resetZoomToken: resetZoomToken,
                editGamepadToken: editGamepadToken,
                onOpenControlCenter: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showControlCenter.toggle()
                    }
                    if showControlCenter {
                        Task { await session.refreshPrivacyAndDisplays() }
                    }
                }
            )
            .ignoresSafeArea()

            if store.settings.showStatsHud || session.desktopRestricted {
                VStack(spacing: 6) {
                    if store.settings.showStatsHud {
                        HStack {
                            Spacer()
                            statsHudPill
                            Spacer()
                        }
                        .padding(.top, 8)
                    }
                    if session.desktopRestricted {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.shield.fill")
                                .foregroundColor(.yellow)
                            Text("電腦目前位於 UAC／鎖屏受限畫面")
                                .font(.caption2.bold())
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.85))
                        .clipShape(Capsule())
                        .padding(.top, store.settings.showStatsHud ? 0 : 8)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            if let toast = toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, 26)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            // FlashLink-style Floating Glassmorphic Control Center Overlay
            if showControlCenter {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showControlCenter = false
                        }
                    }

                floatingControlPanel
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .statusBarHidden(true)
        .alert("輸入文字（支援中文輸入法）", isPresented: $showTextInput) {
            TextField("輸入要傳送到電腦的文字", text: $imeText)
            Button("傳送") {
                sendUtf8Text(imeText)
                imeText = ""
            }
            Button("取消", role: .cancel) { imeText = "" }
        }
        .sheet(isPresented: $showShortcutEditor) {
            shortcutEditorSheet
        }
        .sheet(isPresented: $showAddGame) {
            addGameSheet
        }
        .sheet(isPresented: $showFileTransfer) {
            if let activeHost = session.activeHost ?? store.hosts.first(where: { $0.paired }) {
                FileTransferView(host: activeHost)
            }
        }
    }

    private func showToast(_ msg: String) {
        withAnimation { toastMessage = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                if toastMessage == msg { toastMessage = nil }
            }
        }
    }

    private var statsHudPill: some View {
        let highLatency = session.rttMs >= 80
        let autoSuffix = store.settings.autoBitrate
            ? String(format: "  ·  自動 %.1fM", Double(session.activeTargetBitrateKbps) / 1000.0)
            : ""
        return HStack(spacing: 6) {
            Circle()
                .fill(highLatency ? Color.red : Color.green)
                .frame(width: 7, height: 7)
            Text("\(session.rttMs)ms  ·  \(session.currentFps)幀\(autoSuffix)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(highLatency ? .red : .white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
    }

    // MARK: - Glassmorphic Floating Control Center

    private var floatingControlPanel: some View {
        VStack(spacing: 12) {
            // Header
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.circle.fill")
                        .foregroundColor(accent)
                    Text("懸浮控制中心")
                        .font(.headline)
                        .foregroundColor(.white)
                }
                Spacer()
                Text("\(session.rttMs)ms · \(session.currentFps)fps")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.12))
                    .clipShape(Capsule())

                Button {
                    withAnimation(.easeOut(duration: 0.18)) { showControlCenter = false }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.white.opacity(0.75))
                }
            }

            // Tab Pills
            HStack(spacing: 6) {
                ForEach(ControlTab.allCases) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { activeTab = tab }
                    } label: {
                        Text(tab.rawValue)
                            .font(.caption.bold())
                            .foregroundColor(activeTab == tab ? .white : .white.opacity(0.72))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(activeTab == tab ? accent : Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                }
            }

            ScrollView(showsIndicators: false) {
                switch activeTab {
                case .quick: quickControlsTab
                case .games: gameLauncherTab
                case .quality: qualityAudioTab
                case .display: privacyDisplayTab
                }
            }
            .frame(maxHeight: 290)
        }
        .padding(16)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 24, x: 0, y: 12)
        .padding(.horizontal, 16)
    }

    // MARK: - Tab 1: Quick Controls (2x3 FlashLink Grid)

    private var quickControlsTab: some View {
        VStack(spacing: 12) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                gridTile(
                    icon: store.settings.touchMode == .directTouch ? "hand.tap.fill" : "rectangle.and.hand.point.up.left.filled",
                    title: store.settings.touchMode == .directTouch ? "直接觸控" : "觸控板模式",
                    subtitle: "點擊切換",
                    tint: Color.blue,
                    active: true
                ) {
                    let next: TouchControlMode = store.settings.touchMode == .directTouch ? .trackpad : .directTouch
                    store.settings.touchMode = next
                    store.saveSettings()
                    if next == .trackpad { session.applySystemCursor(visible: true) }
                    showToast("已切換為 \(next.label)")
                }

                gridTile(
                    icon: "keyboard.fill",
                    title: "75% PC 鍵盤",
                    subtitle: "三指輕點呼出",
                    tint: accent,
                    active: false
                ) {
                    showControlCenter = false
                    toggleKeyboardToken += 1
                }

                gridTile(
                    icon: "gamecontroller.fill",
                    title: "虛擬手掣",
                    subtitle: store.settings.showVirtualGamepad ? "已開啟" : "Xbox 佈局",
                    tint: Color.purple,
                    active: store.settings.showVirtualGamepad
                ) {
                    store.settings.showVirtualGamepad.toggle()
                    store.saveSettings()
                    showToast(store.settings.showVirtualGamepad ? "已開啟虛擬手掣" : "已關閉虛擬手掣")
                }

                gridTile(
                    icon: "doc.on.clipboard.fill",
                    title: "貼上剪貼簿",
                    subtitle: "同步手機文字",
                    tint: Color.mint,
                    active: false
                ) {
                    if session.pasteClipboardToPC() {
                        showToast("已將手機剪貼簿傳送到電腦")
                        showControlCenter = false
                    } else {
                        showToast("手機剪貼簿目前係空嘅")
                    }
                }

                gridTile(
                    icon: "character.bubble.fill",
                    title: "輸入中文",
                    subtitle: "iOS 輸入法",
                    tint: Color.indigo,
                    active: false
                ) {
                    showControlCenter = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showTextInput = true }
                }

                gridTile(
                    icon: "arrow.left.arrow.right.circle.fill",
                    title: "檔案傳輸",
                    subtitle: "手機 ⇄ 電腦互傳",
                    tint: Color.cyan,
                    active: false
                ) {
                    showControlCenter = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showFileTransfer = true
                    }
                }

                gridTile(
                    icon: "square.grid.2x2.fill",
                    title: "螢幕快捷鍵",
                    subtitle: store.settings.showPinnedShortcuts ? "顯示中 · 管理" : "已隱藏 · 管理",
                    tint: Color.orange,
                    active: store.settings.showPinnedShortcuts
                ) {
                    showShortcutEditor = true
                }
            }

            // Sensitivity + Cursor + Zoom row
            VStack(spacing: 8) {
                HStack {
                    Text("觸控板靈敏度")
                        .font(.caption.bold())
                        .foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Text(String(format: "%.1f×", store.settings.trackpadSensitivity))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.white.opacity(0.75))
                }
                Slider(value: Binding(
                    get: { store.settings.trackpadSensitivity },
                    set: { v in
                        store.settings.trackpadSensitivity = v
                        store.saveSettings()
                    }
                ), in: 0.3...6.0, step: 0.1)
                .tint(accent)

                HStack(spacing: 8) {
                    pillToggle(
                        title: store.settings.showSystemCursor ? "顯示指標" : "隱藏指標",
                        active: store.settings.showSystemCursor
                    ) {
                        session.applySystemCursor(visible: !store.settings.showSystemCursor)
                    }
                    pillToggle(
                        title: store.settings.showPinnedShortcuts ? "快捷鍵開" : "快捷鍵關",
                        active: store.settings.showPinnedShortcuts
                    ) {
                        store.settings.showPinnedShortcuts.toggle()
                        store.saveSettings()
                    }
                    pillToggle(title: "重設 1× 縮放", active: false) {
                        resetZoomToken += 1
                        showControlCenter = false
                    }
                    pillToggle(title: "自訂手掣鍵位", active: false) {
                        if !store.settings.showVirtualGamepad {
                            store.settings.showVirtualGamepad = true
                            store.saveSettings()
                        }
                        editGamepadToken += 1
                        showControlCenter = false
                    }
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.07))
            .cornerRadius(14)
        }
    }

    // MARK: - Tab 2: One-Click Game & Steam Launcher

    private var gameLauncherTab: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(store.games) { game in
                    gridTile(
                        icon: game.icon,
                        title: game.name,
                        subtitle: game.kind.label,
                        tint: accent,
                        active: false
                    ) {
                        showControlCenter = false
                        showToast("正在啟動 \(game.name)…")
                        Task { await session.launchGameShortcut(game) }
                    }
                }
            }

            Button {
                showAddGame = true
            } label: {
                Label("新增 Steam 遊戲 / 本機 .exe 捷徑", systemImage: "plus.circle.fill")
                    .font(.caption.bold())
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(accent.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    // MARK: - Tab 3: Live Quality & Audio Routing (Photo 1 Style)

    private var qualityAudioTab: some View {
        VStack(spacing: 12) {
            // Quality Presets
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("即時調畫質")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                    Spacer()
                    Text("NVENC 不停流生效")
                        .font(.caption2.bold())
                        .foregroundColor(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.18))
                        .clipShape(Capsule())
                }
                HStack(spacing: 8) {
                    qualityPill("流暢 · 10M", kbps: 10000)
                    qualityPill("高清 · 20M", kbps: 20000)
                    qualityPill("超清 · 40M", kbps: 40000)
                }
                HStack {
                    Text(store.settings.autoBitrate ? "碼率上限" : "目標碼率")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.75))
                    Spacer()
                    if store.settings.autoBitrate {
                        let liveM = String(format: "%.1f", Double(session.activeTargetBitrateKbps) / 1000.0)
                        Text("即時 \(liveM)M / 上限 \(session.currentBitrateKbps / 1000)M · \(session.currentResolution.rawValue) · \(session.currentStreamFps)幀")
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.cyan)
                    } else {
                        Text("\(session.currentBitrateKbps / 1000) Mbps · \(session.currentResolution.rawValue) · \(session.currentStreamFps)幀")
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.cyan)
                    }
                }
                Slider(value: Binding(
                    get: { Double(session.currentBitrateKbps) },
                    set: { session.currentBitrateKbps = Int($0) }
                ), in: 1000...100000, step: 1000, onEditingChanged: { editing in
                    if !editing { session.applyLiveBitrate(session.currentBitrateKbps) }
                })
                .tint(accent)

                Toggle("自動調節碼率（依網路延遲自動升降，以上方碼率為上限）", isOn: Binding(
                    get: { store.settings.autoBitrate },
                    set: { v in
                        session.setAutoBitrateEnabled(v)
                        showToast(v ? "已開啟自動調節碼率" : "已切回固定碼率 \(session.currentBitrateKbps / 1000)M")
                    }
                ))
                .font(.caption2)
                .foregroundColor(.white.opacity(0.9))
                .tint(accent)

                HStack(spacing: 6) {
                    ForEach([30, 60, 90, 120], id: \.self) { fps in
                        pillToggle(title: "\(fps) FPS", active: session.currentStreamFps == fps) {
                            session.applyLiveFps(fps)
                        }
                    }
                }
                HStack(spacing: 6) {
                    ForEach(ResolutionPreset.allCases) { r in
                        pillToggle(title: r.rawValue, active: session.currentResolution == r) {
                            session.applyLiveResolution(r)
                        }
                    }
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.08))
            .cornerRadius(14)

            // Full Desktop Audio Routing
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("全桌面音訊路由")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                    Spacer()
                    Text("保留電腦原音量")
                        .font(.caption2)
                        .foregroundColor(accent)
                }
                HStack(spacing: 6) {
                    ForEach(AudioRouteMode.allCases) { mode in
                        pillToggle(title: mode.label, active: store.settings.audioRoute == mode) {
                            session.setAudioRoute(mode)
                            showToast("聲音已切換：\(mode.label)")
                        }
                    }
                }
                Toggle("頂部即時延遲與幀率浮窗", isOn: Binding(
                    get: { store.settings.showStatsHud },
                    set: { v in
                        store.settings.showStatsHud = v
                        store.saveSettings()
                    }
                ))
                .font(.caption)
                .foregroundColor(.white)
                .tint(accent)
            }
            .padding(12)
            .background(Color.white.opacity(0.08))
            .cornerRadius(14)
        }
    }

    // MARK: - Tab 4: Privacy & Multi-Display

    private var privacyDisplayTab: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("隱私防窺黑屏")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                    Spacer()
                    Text(session.privacyState.rawValue)
                        .font(.caption.bold())
                        .foregroundColor(session.privacyState == .on ? .green : .white.opacity(0.75))
                }
                if let desk = session.desktopInfo {
                    Text("目前顯示：\(desk.displayLabel)")
                        .font(.caption2)
                        .foregroundColor(.cyan.opacity(0.9))
                }
                Toggle("防窺時自動匹配虛擬屏解析度 (v1.3+)", isOn: Binding(
                    get: { store.settings.matchPrivacyResolution },
                    set: { v in
                        store.settings.matchPrivacyResolution = v
                        store.saveSettings()
                    }
                ))
                .font(.caption2)
                .foregroundColor(.white.opacity(0.9))
                .tint(accent)
                if session.privacyState == .on || session.privacyState == .off {
                    Button {
                        session.togglePrivacy(session.privacyState != .on)
                    } label: {
                        Text(session.privacyState == .on ? "關閉防窺（恢復電腦實體螢幕）" : "開啟防窺（熄滅電腦實體螢幕）")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(session.privacyState == .on ? Color.orange : accent)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    if session.privacyState == .on {
                        Button {
                            Task {
                                let ok = await session.matchPrivacyVirtualResolution()
                                showToast(ok ? "已將防窺虛擬屏匹配為目前串流解析度" : "電腦端未支援或暫無法調整虛擬屏解析度")
                            }
                        } label: {
                            Text("立即匹配虛擬屏解析度 (\(session.currentResolution.rawValue))")
                                .font(.caption2.bold())
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                } else if !session.privacyReason.isEmpty {
                    Text(session.privacyReason)
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.08))
            .cornerRadius(14)

            // Displays
            VStack(alignment: .leading, spacing: 8) {
                Text("多顯示器切換")
                    .font(.caption.bold())
                    .foregroundColor(.white)
                if !session.displays.isEmpty {
                    ForEach(Array(session.displays.enumerated()), id: \.element.id) { idx, disp in
                        Button {
                            session.selectDisplay(id: disp.id)
                        } label: {
                            HStack {
                                Text("顯示器 \(idx + 1) · \(disp.name)")
                                    .font(.caption)
                                    .foregroundColor(.white)
                                Spacer()
                                if disp.isCurrent {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(accent)
                                }
                            }
                            .padding(10)
                            .background(disp.isCurrent ? accent.opacity(0.22) : Color.white.opacity(0.06))
                            .cornerRadius(10)
                        }
                    }
                } else {
                    Text(session.displayNotice.isEmpty ? "正在讀取顯示器…" : session.displayNotice)
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.08))
            .cornerRadius(14)

            // Disconnect Actions
            HStack(spacing: 8) {
                if session.privacyState == .on {
                    Button {
                        showControlCenter = false
                        session.disconnect(lockScreenOnPrivacy: false)
                    } label: {
                        Text("斷開並恢復螢幕")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.gray.opacity(0.5))
                            .cornerRadius(10)
                    }
                    Button {
                        showControlCenter = false
                        session.disconnect(lockScreenOnPrivacy: true)
                    } label: {
                        Text("斷開並鎖屏")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.red.opacity(0.85))
                            .cornerRadius(10)
                    }
                } else {
                    Button {
                        showControlCenter = false
                        session.disconnect()
                    } label: {
                        Text("結束串流返回首頁")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.red.opacity(0.85))
                            .cornerRadius(10)
                    }
                }
            }
        }
    }

    // MARK: - Helper UI Components

    private func gridTile(icon: String, title: String, subtitle: String, tint: Color, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundColor(active ? .white : tint)
                    .frame(width: 34, height: 34)
                    .background(active ? tint : tint.opacity(0.20))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(active ? tint.opacity(0.24) : Color.white.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(active ? tint.opacity(0.65) : Color.white.opacity(0.10), lineWidth: 1)
            )
            .cornerRadius(14)
        }
    }

    private func qualityPill(_ label: String, kbps: Int) -> some View {
        let selected = abs(session.currentBitrateKbps - kbps) < 1000
        return Button {
            session.applyLiveBitrate(kbps)
        } label: {
            Text(label)
                .font(.caption2.bold())
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(selected ? Color.blue : Color.white.opacity(0.12))
                .clipShape(Capsule())
        }
    }

    private func pillToggle(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.bold())
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(active ? accent : Color.white.opacity(0.12))
                .clipShape(Capsule())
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
                Section(newGameKind == .steamAppId ? "Steam AppID" : "Windows .exe 路徑") {
                    TextField(
                        newGameKind == .steamAppId ? "例如 1245620" : "例如 D:\\Games\\MyGame\\game.exe",
                        text: $newGameTarget
                    )
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                }
                Section {
                    Button("儲存捷徑") {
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
                }
            }
            .navigationTitle("新增遊戲捷徑")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showAddGame = false }
                }
            }
        }
    }

    private var shortcutEditorSheet: some View {
        NavigationView {
            List {
                Section("已儲存快捷鍵（勾選固定到螢幕上）") {
                    ForEach($store.shortcuts) { $key in
                        Toggle(key.label, isOn: $key.pinned)
                            .onChange(of: key.pinned) { _ in store.saveShortcuts() }
                    }
                    .onDelete { idx in
                        store.shortcuts.remove(atOffsets: idx)
                        store.saveShortcuts()
                    }
                }
                Section("新增自訂按鍵") {
                    TextField("按鈕名稱（例如 Ctrl+S / 快進）", text: $newShortcutLabel)
                    Picker("主按鍵", selection: $newShortcutVk) {
                        Text("Space (空白鍵)").tag(UInt16(0x20))
                        Text("Enter (確定)").tag(UInt16(0x0D))
                        Text("Esc").tag(UInt16(0x1B))
                        Text("Tab").tag(UInt16(0x09))
                        Text("Page Down").tag(UInt16(0x22))
                        Text("Page Up").tag(UInt16(0x21))
                        Text("S").tag(UInt16(0x53))
                        Text("Z").tag(UInt16(0x5A))
                        Text("C").tag(UInt16(0x43))
                        Text("V").tag(UInt16(0x56))
                        Text("F4").tag(UInt16(0x73))
                        Text("F5").tag(UInt16(0x74))
                        Text("F11").tag(UInt16(0x7A))
                    }
                    Toggle("Ctrl", isOn: $newShortcutCtrl)
                    Toggle("Alt", isOn: $newShortcutAlt)
                    Toggle("Shift", isOn: $newShortcutShift)
                    Button("新增並固定") {
                        var mods: Int8 = 0
                        if newShortcutShift { mods |= 0x01 }
                        if newShortcutCtrl { mods |= 0x02 }
                        if newShortcutAlt { mods |= 0x04 }
                        let label = newShortcutLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        let item = CustomShortcutKey(
                            label: label.isEmpty ? "快捷鍵" : label,
                            keyCodes: [Int16(bitPattern: newShortcutVk)],
                            modifiers: mods,
                            pinned: true,
                            normX: 0.85,
                            normY: 0.45
                        )
                        store.shortcuts.append(item)
                        store.saveShortcuts()
                        newShortcutLabel = ""
                    }
                }
            }
            .navigationTitle("自訂快捷按鍵")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showShortcutEditor = false }
                }
            }
        }
    }

    private func sendUtf8Text(_ text: String) {
        session.sendTextPaced(text)
    }
}

// MARK: - UIKit Host Wrapper

struct StreamViewControllerWrapper: UIViewControllerRepresentable {
    @ObservedObject var session: StreamSessionManager
    @ObservedObject var store: HostStore
    let toggleKeyboardToken: Int
    let resetZoomToken: Int
    let editGamepadToken: Int
    let onOpenControlCenter: () -> Void

    func makeUIViewController(context: Context) -> StreamViewController {
        StreamViewController(session: session, store: store, onOpenControlCenter: onOpenControlCenter)
    }

    func updateUIViewController(_ uiViewController: StreamViewController, context: Context) {
        uiViewController.syncSettings(
            toggleKeyboardToken: toggleKeyboardToken,
            resetZoomToken: resetZoomToken,
            editGamepadToken: editGamepadToken
        )
    }
}

final class StreamViewController: UIViewController, UIGestureRecognizerDelegate {
    private let session: StreamSessionManager
    private let store: HostStore
    private let onOpenControlCenter: () -> Void

    private let videoCanvas = UIView()
    private let gamepadView = VirtualGamepadOverlayView()
    private let orbButton = UIButton(type: .custom)
    private let keyboardView = VirtualKeyboardOverlayView()
    private let dockButton = UIButton(type: .system)
    private var shortcutButtons: [String: UIButton] = [:]

    private var keyboardVisible = false
    private var lastToggleToken = 0
    private var lastResetZoomToken = 0
    private var lastEditGamepadToken = 0

    // Zoom & pan & scroll state
    private var currentZoom: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    private var pinchActivated = false
    private var trackpadAccumX: CGFloat = 0
    private var trackpadAccumY: CGFloat = 0
    private var scrollAccumY: CGFloat = 0
    private var trackpadDragging = false
    private var lastLongPressPoint: CGPoint = .zero
    private var directDragging = false

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init(session: StreamSessionManager, store: HostStore, onOpenControlCenter: @escaping () -> Void) {
        self.session = session
        self.store = store
        self.onOpenControlCenter = onOpenControlCenter
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true

        videoCanvas.frame = view.bounds
        videoCanvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoCanvas.backgroundColor = .black
        videoCanvas.isUserInteractionEnabled = !store.settings.showVirtualGamepad
        view.addSubview(videoCanvas)

        session.videoLayer.displayLayer.frame = videoCanvas.bounds
        videoCanvas.layer.addSublayer(session.videoLayer.displayLayer)

        gamepadView.frame = view.bounds
        gamepadView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        gamepadView.isHidden = !store.settings.showVirtualGamepad
        view.addSubview(gamepadView)

        setupGestures()
        setupFloatingOrb()
        setupKeyboard()
        rebuildShortcutButtons()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        session.videoLayer.displayLayer.frame = videoCanvas.bounds
        layoutOrb()
        layoutKeyboard()
        layoutShortcutButtons()
    }

    func syncSettings(toggleKeyboardToken: Int, resetZoomToken: Int, editGamepadToken: Int) {
        if toggleKeyboardToken != lastToggleToken {
            lastToggleToken = toggleKeyboardToken
            toggleKeyboard()
        }
        if resetZoomToken != lastResetZoomToken {
            lastResetZoomToken = resetZoomToken
            resetZoom()
        }
        if editGamepadToken != lastEditGamepadToken {
            lastEditGamepadToken = editGamepadToken
            gamepadView.isHidden = false
            gamepadView.isEditingLayout = true
            view.bringSubviewToFront(gamepadView)
            view.bringSubviewToFront(orbButton)
        }
        let gamepadActive = store.settings.showVirtualGamepad
        gamepadView.isHidden = !gamepadActive
        if !gamepadActive {
            gamepadView.isEditingLayout = false
        }
        // Disable screen touch/mouse controls whenever virtual gamepad is active
        videoCanvas.isUserInteractionEnabled = !gamepadActive
        orbButton.tintColor = UIColor(store.settings.theme.accentColor)
        rebuildShortcutButtons()
    }

    // MARK: - Gestures

    private func setupGestures() {
        let tap1 = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        tap1.numberOfTouchesRequired = 1
        tap1.delegate = self

        let tap2 = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        tap2.numberOfTouchesRequired = 2
        tap2.delegate = self

        let tap3 = UITapGestureRecognizer(target: self, action: #selector(handleThreeFingerTap(_:)))
        tap3.numberOfTouchesRequired = 3
        tap3.delegate = self

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 14
        longPress.delegate = self

        let pan1 = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerPan(_:)))
        pan1.minimumNumberOfTouches = 1
        pan1.maximumNumberOfTouches = 1
        pan1.delegate = self

        let pan2 = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        pan2.minimumNumberOfTouches = 2
        pan2.maximumNumberOfTouches = 2
        pan2.delegate = self

        let pan3 = UIPanGestureRecognizer(target: self, action: #selector(handleThreeFingerPan(_:)))
        pan3.minimumNumberOfTouches = 3
        pan3.maximumNumberOfTouches = 3
        pan3.delegate = self

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self

        // Keep 2-finger right-click instant (do not wait for 3-finger tap failure)
        tap1.require(toFail: tap2)

        videoCanvas.addGestureRecognizer(tap1)
        videoCanvas.addGestureRecognizer(tap2)
        videoCanvas.addGestureRecognizer(tap3)
        videoCanvas.addGestureRecognizer(longPress)
        videoCanvas.addGestureRecognizer(pan1)
        videoCanvas.addGestureRecognizer(pan2)
        videoCanvas.addGestureRecognizer(pan3)
        videoCanvas.addGestureRecognizer(pinch)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Never allow pinch to hijack two-finger scrolling
        return false
    }

    @objc private func handleSingleTap(_ g: UITapGestureRecognizer) {
        if store.settings.touchMode == .directTouch {
            let pt = g.location(in: videoCanvas)
            sendMousePos(pt)
            showTapRing(at: g.location(in: view))
            _ = fl_ml_send_mouse_button(0x07, 0x01)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                _ = fl_ml_send_mouse_button(0x08, 0x01)
            }
        } else {
            _ = fl_ml_send_mouse_button(0x07, 0x01)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                _ = fl_ml_send_mouse_button(0x08, 0x01)
            }
        }
    }

    @objc private func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        haptic.impactOccurred()
        if store.settings.touchMode == .directTouch {
            let pt = g.location(in: videoCanvas)
            sendMousePos(pt)
            showTapRing(at: g.location(in: view), color: .systemPink)
        } else {
            showTapRing(at: g.location(in: view), color: .systemPink)
        }
        _ = fl_ml_send_mouse_button(0x07, 0x03)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            _ = fl_ml_send_mouse_button(0x08, 0x03)
        }
    }

    @objc private func handleThreeFingerTap(_ g: UITapGestureRecognizer) {
        toggleKeyboard()
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        if store.settings.touchMode == .directTouch {
            if g.state == .began {
                haptic.impactOccurred()
                let pt = g.location(in: videoCanvas)
                sendMousePos(pt)
                showTapRing(at: g.location(in: view), color: .systemPink)
                _ = fl_ml_send_mouse_button(0x07, 0x03)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    _ = fl_ml_send_mouse_button(0x08, 0x03)
                }
            }
        } else {
            let loc = g.location(in: view)
            switch g.state {
            case .began:
                haptic.impactOccurred()
                trackpadDragging = true
                lastLongPressPoint = loc
                showTapRing(at: loc, color: .systemCyan)
                _ = fl_ml_send_mouse_button(0x07, 0x01)
            case .changed:
                if trackpadDragging {
                    let dx = loc.x - lastLongPressPoint.x
                    let dy = loc.y - lastLongPressPoint.y
                    lastLongPressPoint = loc
                    let sens = CGFloat(store.settings.trackpadSensitivity)
                    trackpadAccumX += dx * sens
                    trackpadAccumY += dy * sens
                    let ix = Int16(clamping: Int(trackpadAccumX))
                    let iy = Int16(clamping: Int(trackpadAccumY))
                    trackpadAccumX -= CGFloat(ix)
                    trackpadAccumY -= CGFloat(iy)
                    if ix != 0 || iy != 0 {
                        _ = fl_ml_send_mouse_move(ix, iy)
                    }
                }
            case .ended, .cancelled, .failed:
                if trackpadDragging {
                    trackpadDragging = false
                    _ = fl_ml_send_mouse_button(0x08, 0x01)
                }
            default:
                break
            }
        }
    }

    @objc private func handleOneFingerPan(_ g: UIPanGestureRecognizer) {
        if store.settings.touchMode == .directTouch {
            let pt = g.location(in: videoCanvas)
            switch g.state {
            case .began:
                directDragging = true
                sendMousePos(pt)
                _ = fl_ml_send_mouse_button(0x07, 0x01)
            case .changed:
                sendMousePos(pt)
            case .ended, .cancelled:
                if directDragging {
                    directDragging = false
                    sendMousePos(pt)
                    _ = fl_ml_send_mouse_button(0x08, 0x01)
                }
            default:
                break
            }
        } else {
            let delta = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            let sens = CGFloat(store.settings.trackpadSensitivity)
            trackpadAccumX += delta.x * sens
            trackpadAccumY += delta.y * sens
            let ix = Int16(clamping: Int(trackpadAccumX))
            let iy = Int16(clamping: Int(trackpadAccumY))
            trackpadAccumX -= CGFloat(ix)
            trackpadAccumY -= CGFloat(iy)
            if ix != 0 || iy != 0 {
                _ = fl_ml_send_mouse_move(ix, iy)
            }
        }
    }

    @objc private func handleTwoFingerPan(_ g: UIPanGestureRecognizer) {
        if g.state == .began {
            scrollAccumY = 0
        }
        let delta = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        if currentZoom > 1.08 {
            panOffset.x += delta.x
            panOffset.y += delta.y
            applyVideoTransform()
        } else {
            // Smooth two-finger vertical scroll in both Trackpad and Direct Touch modes
            scrollAccumY += delta.y * 8.0
            let step = Int(scrollAccumY)
            if abs(step) >= 12 {
                scrollAccumY -= CGFloat(step)
                let scrollAmount = Int16(clamping: step)
                _ = fl_ml_send_high_res_scroll(scrollAmount)
            }
        }
    }

    @objc private func handleThreeFingerPan(_ g: UIPanGestureRecognizer) {
        guard store.settings.touchMode == .trackpad else { return }
        switch g.state {
        case .began:
            if !trackpadDragging {
                trackpadDragging = true
                _ = fl_ml_send_mouse_button(0x07, 0x01)
            }
        case .changed:
            let delta = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            let sens = CGFloat(store.settings.trackpadSensitivity)
            let ix = Int16(clamping: Int(delta.x * sens))
            let iy = Int16(clamping: Int(delta.y * sens))
            if ix != 0 || iy != 0 { _ = fl_ml_send_mouse_move(ix, iy) }
        case .ended, .cancelled:
            if trackpadDragging {
                trackpadDragging = false
                _ = fl_ml_send_mouse_button(0x08, 0x01)
            }
        default:
            break
        }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchActivated = false
        case .changed:
            // Require deliberate pinch/spread (>16%) so parallel 2-finger scrolling never triggers zoom
            if !pinchActivated {
                if abs(g.scale - 1.0) < 0.16 {
                    return
                }
                pinchActivated = true
                g.scale = 1.0
                return
            }
            currentZoom = max(1.0, min(4.0, currentZoom * g.scale))
            g.scale = 1.0
            if currentZoom <= 1.04 {
                currentZoom = 1.0
                panOffset = .zero
            }
            applyVideoTransform()
        case .ended, .cancelled:
            pinchActivated = false
        default:
            break
        }
    }

    private func resetZoom() {
        currentZoom = 1.0
        panOffset = .zero
        UIView.animate(withDuration: 0.2) {
            self.applyVideoTransform()
        }
    }

    private func applyVideoTransform() {
        let maxX = max(0, (view.bounds.width * (currentZoom - 1.0)) / 2.0)
        let maxY = max(0, (view.bounds.height * (currentZoom - 1.0)) / 2.0)
        panOffset.x = max(-maxX, min(maxX, panOffset.x))
        panOffset.y = max(-maxY, min(maxY, panOffset.y))
        videoCanvas.transform = CGAffineTransform(translationX: panOffset.x, y: panOffset.y)
            .scaledBy(x: currentZoom, y: currentZoom)
    }

    private func sendMousePos(_ pt: CGPoint) {
        let rect = videoFrameRect(in: videoCanvas.bounds)
        guard rect.width > 0, rect.height > 0 else { return }
        let nx = max(0.0, min(1.0, (pt.x - rect.minX) / rect.width))
        let ny = max(0.0, min(1.0, (pt.y - rect.minY) / rect.height))
        let refW: Int16 = 10000
        let refH: Int16 = 10000
        let x = Int16(clamping: Int((nx * CGFloat(refW)).rounded()))
        let y = Int16(clamping: Int((ny * CGFloat(refH)).rounded()))
        _ = fl_ml_send_mouse_position(x, y, refW, refH)
    }

    private func videoFrameRect(in bounds: CGRect) -> CGRect {
        let dims = session.currentResolution.dimensions(screenBounds: UIScreen.main.bounds.size)
        let videoAspect = CGFloat(dims.width) / max(1.0, CGFloat(dims.height))
        let viewAspect = bounds.width / max(1.0, bounds.height)
        if viewAspect > videoAspect {
            let h = bounds.height
            let w = h * videoAspect
            return CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: h)
        } else {
            let w = bounds.width
            let h = w / videoAspect
            return CGRect(x: 0, y: (bounds.height - h) / 2, width: w, height: h)
        }
    }

    private func showTapRing(at point: CGPoint, color: UIColor = .white) {
        let ring = UIView(frame: CGRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32))
        ring.layer.cornerRadius = 16
        ring.layer.borderWidth = 2
        ring.layer.borderColor = color.withAlphaComponent(0.75).cgColor
        ring.isUserInteractionEnabled = false
        view.addSubview(ring)
        UIView.animate(withDuration: 0.28, animations: {
            ring.transform = CGAffineTransform(scaleX: 1.5, y: 1.5)
            ring.alpha = 0
        }) { _ in
            ring.removeFromSuperview()
        }
    }

    // MARK: - Floating Lightning Orb

    private func setupFloatingOrb() {
        orbButton.frame = CGRect(x: 0, y: 0, width: 48, height: 48)
        orbButton.layer.cornerRadius = 24
        orbButton.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        orbButton.layer.borderWidth = 1.6
        orbButton.layer.borderColor = UIColor.white.withAlphaComponent(0.38).cgColor
        let img = UIImage(systemName: "bolt.fill")
        orbButton.setImage(img, for: .normal)
        orbButton.tintColor = UIColor(store.settings.theme.accentColor)
        orbButton.addTarget(self, action: #selector(orbTapped), for: .touchUpInside)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(orbDragged(_:)))
        orbButton.addGestureRecognizer(drag)
        view.addSubview(orbButton)
    }

    private func layoutOrb() {
        let safe = view.safeAreaInsets
        let minX = safe.left + 28
        let maxX = max(minX, view.bounds.width - safe.right - 28)
        let minY = safe.top + 28
        let maxY = max(minY, view.bounds.height - safe.bottom - 28)
        let x = minX + (maxX - minX) * CGFloat(store.settings.orbNormX)
        let y = minY + (maxY - minY) * CGFloat(store.settings.orbNormY)
        orbButton.center = CGPoint(x: x, y: y)
    }

    @objc private func orbTapped() {
        onOpenControlCenter()
    }

    @objc private func orbDragged(_ g: UIPanGestureRecognizer) {
        let delta = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        let safe = view.safeAreaInsets
        let minX = safe.left + 28
        let maxX = max(minX, view.bounds.width - safe.right - 28)
        let minY = safe.top + 28
        let maxY = max(minY, view.bounds.height - safe.bottom - 28)

        let nx = max(minX, min(maxX, orbButton.center.x + delta.x))
        let ny = max(minY, min(maxY, orbButton.center.y + delta.y))
        orbButton.center = CGPoint(x: nx, y: ny)

        if g.state == .ended {
            store.settings.orbNormX = maxX > minX ? Double((nx - minX) / (maxX - minX)) : 0.06
            store.settings.orbNormY = maxY > minY ? Double((ny - minY) / (maxY - minY)) : 0.22
            store.saveSettings()
        }
    }

    // MARK: - 75% Virtual Keyboard

    private func setupKeyboard() {
        keyboardView.isHidden = true
        keyboardView.onCollapseRequested = { [weak self] in
            self?.collapseKeyboardToDock()
        }
        view.addSubview(keyboardView)

        dockButton.setTitle("⌨ 鍵盤", for: .normal)
        dockButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        dockButton.tintColor = .white
        dockButton.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        dockButton.layer.cornerRadius = 14
        dockButton.layer.borderWidth = 1
        dockButton.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
        dockButton.isHidden = true
        dockButton.addTarget(self, action: #selector(restoreKeyboardFromDock), for: .touchUpInside)
        view.addSubview(dockButton)
    }

    private func layoutKeyboard() {
        let safe = view.safeAreaInsets
        let availW = view.bounds.width - safe.left - safe.right - 16
        let kw = min(740, max(320, availW))
        let kh = min(245, max(165, view.bounds.height * 0.48))
        if keyboardView.frame.size == .zero {
            keyboardView.frame = CGRect(
                x: (view.bounds.width - kw) / 2,
                y: view.bounds.height - safe.bottom - kh - 8,
                width: kw,
                height: kh
            )
        }
        dockButton.frame = CGRect(
            x: view.bounds.width - safe.right - 76,
            y: view.bounds.height / 2 - 16,
            width: 68,
            height: 32
        )
    }

    private func toggleKeyboard() {
        keyboardVisible.toggle()
        if keyboardVisible {
            dockButton.isHidden = true
            layoutKeyboard()
            keyboardView.isHidden = false
            view.bringSubviewToFront(keyboardView)
            view.bringSubviewToFront(orbButton)
        } else {
            keyboardView.isHidden = true
            dockButton.isHidden = true
        }
    }

    private func collapseKeyboardToDock() {
        keyboardVisible = false
        keyboardView.isHidden = true
        dockButton.isHidden = false
        view.bringSubviewToFront(dockButton)
    }

    @objc private func restoreKeyboardFromDock() {
        toggleKeyboard()
    }

    // MARK: - Pinned Custom Shortcut Keys

    private func rebuildShortcutButtons() {
        let show = store.settings.showPinnedShortcuts
        let pinned = show ? store.shortcuts.filter { $0.pinned } : []
        let activeIds = Set(pinned.map { $0.id })

        for (id, btn) in shortcutButtons where !activeIds.contains(id) {
            btn.removeFromSuperview()
            shortcutButtons.removeValue(forKey: id)
        }

        for item in pinned {
            let btn: UIButton
            if let existing = shortcutButtons[item.id] {
                btn = existing
            } else {
                btn = UIButton(type: .custom)
                btn.layer.cornerRadius = 12
                btn.layer.borderWidth = 1
                btn.layer.borderColor = UIColor.white.withAlphaComponent(0.32).cgColor
                btn.backgroundColor = UIColor.black.withAlphaComponent(0.46)
                btn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
                btn.setTitleColor(.white, for: .normal)
                btn.accessibilityIdentifier = item.id
                btn.addTarget(self, action: #selector(shortcutDown(_:)), for: .touchDown)
                btn.addTarget(self, action: #selector(shortcutUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
                let drag = UIPanGestureRecognizer(target: self, action: #selector(shortcutDragged(_:)))
                btn.addGestureRecognizer(drag)
                view.insertSubview(btn, belowSubview: orbButton)
                shortcutButtons[item.id] = btn
            }
            btn.setTitle(item.label, for: .normal)
            btn.sizeToFit()
            btn.frame.size = CGSize(width: max(56, btn.frame.width + 20), height: 34)
        }
        layoutShortcutButtons()
    }

    private func layoutShortcutButtons() {
        for item in store.shortcuts where item.pinned {
            guard let btn = shortcutButtons[item.id] else { continue }
            btn.center = CGPoint(
                x: max(36, min(view.bounds.width - 36, view.bounds.width * CGFloat(item.normX))),
                y: max(36, min(view.bounds.height - 36, view.bounds.height * CGFloat(item.normY)))
            )
        }
    }

    @objc private func shortcutDown(_ sender: UIButton) {
        sender.backgroundColor = UIColor(store.settings.theme.accentColor).withAlphaComponent(0.75)
        guard let id = sender.accessibilityIdentifier,
              let item = store.shortcuts.first(where: { $0.id == id }) else { return }
        for vk in item.keyCodes {
            let code = Int16(bitPattern: 0x8000 | UInt16(bitPattern: vk))
            _ = fl_ml_send_keyboard(code, 0x03, item.modifiers)
        }
    }

    @objc private func shortcutUp(_ sender: UIButton) {
        sender.backgroundColor = UIColor.black.withAlphaComponent(0.46)
        guard let id = sender.accessibilityIdentifier,
              let item = store.shortcuts.first(where: { $0.id == id }) else { return }
        for vk in item.keyCodes.reversed() {
            let code = Int16(bitPattern: 0x8000 | UInt16(bitPattern: vk))
            _ = fl_ml_send_keyboard(code, 0x04, item.modifiers)
        }
    }

    @objc private func shortcutDragged(_ g: UIPanGestureRecognizer) {
        guard let btn = g.view as? UIButton, let id = btn.accessibilityIdentifier else { return }
        let delta = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        let nx = max(36, min(view.bounds.width - 36, btn.center.x + delta.x))
        let ny = max(36, min(view.bounds.height - 36, btn.center.y + delta.y))
        btn.center = CGPoint(x: nx, y: ny)
        if g.state == .ended, let idx = store.shortcuts.firstIndex(where: { $0.id == id }) {
            store.shortcuts[idx].normX = Double(nx / max(1, view.bounds.width))
            store.shortcuts[idx].normY = Double(ny / max(1, view.bounds.height))
            store.saveShortcuts()
        }
    }
}
