// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

struct StreamPlayerScreen: View {
    @ObservedObject var session: StreamSessionManager
    @ObservedObject var store = HostStore.shared
    @State private var showControlCenter = false
    @State private var showTextInput = false
    @State private var imeText = ""
    @State private var showShortcutEditor = false
    @State private var newShortcutLabel = ""
    @State private var newShortcutVk: UInt16 = 0x20
    @State private var newShortcutCtrl = false
    @State private var newShortcutAlt = false
    @State private var newShortcutShift = false
    @State private var toggleKeyboardToken = 0
    @State private var resetZoomToken = 0

    var body: some View {
        ZStack {
            StreamViewControllerWrapper(
                session: session,
                store: store,
                toggleKeyboardToken: toggleKeyboardToken,
                resetZoomToken: resetZoomToken,
                onOpenControlCenter: { showControlCenter = true }
            )
            .ignoresSafeArea()

            if store.settings.showStatsHud {
                VStack {
                    HStack {
                        Spacer()
                        statsHudPill
                        Spacer()
                    }
                    .padding(.top, 8)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .statusBarHidden(true)
        .sheet(isPresented: $showControlCenter) {
            controlCenterSheet
        }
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
    }

    private var statsHudPill: some View {
        let highLatency = session.rttMs >= 80
        return HStack(spacing: 6) {
            Circle()
                .fill(highLatency ? Color.red : Color.green)
                .frame(width: 7, height: 7)
            Text("\(session.rttMs)ms  ·  \(session.currentFps)幀")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(highLatency ? .red : .white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.6))
        .clipShape(Capsule())
    }

    private var controlCenterSheet: some View {
        NavigationView {
            List {
                Section("連線狀態") {
                    HStack {
                        Text("連線路徑")
                        Spacer()
                        Text(session.routeLabel.isEmpty ? "已連線" : session.routeLabel)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("即時延遲 / 幀率")
                        Spacer()
                        Text("\(session.rttMs) ms · \(session.currentFps) fps")
                            .monospacedDigit()
                            .foregroundColor(session.rttMs >= 80 ? .red : .secondary)
                    }
                }

                Section("觸控與輸入") {
                    Picker("觸控模式", selection: Binding(
                        get: { store.settings.touchMode },
                        set: { mode in
                            store.settings.touchMode = mode
                            store.saveSettings()
                            if mode == .trackpad {
                                session.applySystemCursor(visible: true)
                            }
                        }
                    )) {
                        ForEach(TouchControlMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if store.settings.touchMode == .trackpad {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("觸控板靈敏度")
                                Spacer()
                                Text(String(format: "%.1f×", store.settings.trackpadSensitivity))
                                    .foregroundColor(.secondary)
                            }
                            Slider(value: Binding(
                                get: { store.settings.trackpadSensitivity },
                                set: { v in
                                    store.settings.trackpadSensitivity = v
                                    store.saveSettings()
                                }
                            ), in: 0.3...6.0, step: 0.1)
                        }
                    }

                    Toggle("顯示電腦滑鼠指標", isOn: Binding(
                        get: { store.settings.showSystemCursor },
                        set: { session.applySystemCursor(visible: $0) }
                    ))

                    Button("開關 75% PC 虛擬鍵盤（三指輕點）") {
                        showControlCenter = false
                        toggleKeyboardToken += 1
                    }

                    Button("輸入文字（中文 / 長文本）") {
                        showControlCenter = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showTextInput = true
                        }
                    }

                    Button("重設畫面縮放 (1×)") {
                        resetZoomToken += 1
                        showControlCenter = false
                    }
                }

                Section("螢幕快捷按鍵") {
                    Toggle("在畫面上顯示固定按鍵", isOn: Binding(
                        get: { store.settings.showPinnedShortcuts },
                        set: { v in
                            store.settings.showPinnedShortcuts = v
                            store.saveSettings()
                        }
                    ))
                    Button("管理 / 新增自訂按鍵") {
                        showShortcutEditor = true
                    }
                }

                Section("即時畫質與串流狀態") {
                    HStack {
                        Text("畫質檔位")
                        Spacer()
                        Button("10M") { session.applyLiveBitrate(10000) }.buttonStyle(.bordered)
                        Button("20M") { session.applyLiveBitrate(20000) }.buttonStyle(.bordered)
                        Button("40M") { session.applyLiveBitrate(40000) }.buttonStyle(.bordered)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("自訂碼率")
                            Spacer()
                            Text(String(format: "%.1f Mbps", Double(session.currentBitrateKbps) / 1000.0))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: Binding(
                            get: { Double(session.currentBitrateKbps) },
                            set: { session.currentBitrateKbps = Int($0) }
                        ), in: 1000...100000, step: 1000, onEditingChanged: { editing in
                            if !editing {
                                session.applyLiveBitrate(session.currentBitrateKbps)
                            }
                        })
                    }

                    Picker("幀率 (FPS)", selection: Binding(
                        get: { session.currentStreamFps },
                        set: { session.applyLiveFps($0) }
                    )) {
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                        Text("90 FPS").tag(90)
                        Text("120 FPS").tag(120)
                    }

                    Picker("解析度", selection: Binding(
                        get: { session.currentResolution },
                        set: { session.applyLiveResolution($0) }
                    )) {
                        ForEach(ResolutionPreset.allCases) { r in
                            Text(r.label).tag(r)
                        }
                    }

                    Toggle("顯示即時延遲與幀率浮窗", isOn: Binding(
                        get: { store.settings.showStatsHud },
                        set: { v in
                            store.settings.showStatsHud = v
                            store.saveSettings()
                        }
                    ))
                }

                Section("聲音路由") {
                    Picker("聲音播放位置", selection: Binding(
                        get: { store.settings.audioRoute },
                        set: { session.setAudioRoute($0) }
                    )) {
                        ForEach(AudioRouteMode.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                }

                Section("隱私防窺與多螢幕") {
                    HStack {
                        Text("實體螢幕防窺黑屏")
                        Spacer()
                        Text(session.privacyState.rawValue)
                            .foregroundColor(.secondary)
                    }
                    if session.privacyState == .on || session.privacyState == .off {
                        Button(session.privacyState == .on ? "關閉防窺（恢復電腦螢幕）" : "開啟防窺（熄滅電腦實體螢幕）") {
                            session.togglePrivacy(session.privacyState != .on)
                        }
                    } else if !session.privacyReason.isEmpty {
                        Text(session.privacyReason)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if !session.displays.isEmpty {
                        ForEach(Array(session.displays.enumerated()), id: \.element.id) { idx, disp in
                            Button {
                                session.selectDisplay(id: disp.id)
                            } label: {
                                HStack {
                                    Text("顯示器 \(idx + 1) · \(disp.name)")
                                    Spacer()
                                    if disp.isCurrent {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(store.settings.theme.accentColor)
                                    }
                                }
                            }
                        }
                    } else if !session.displayNotice.isEmpty {
                        Text(session.displayNotice)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    if session.privacyState == .on {
                        Button("結束串流並恢復電腦螢幕") {
                            showControlCenter = false
                            session.disconnect(lockScreenOnPrivacy: false)
                        }
                        Button("結束串流並鎖定電腦 (Win+L)", role: .destructive) {
                            showControlCenter = false
                            session.disconnect(lockScreenOnPrivacy: true)
                        }
                    } else {
                        Button("結束串流返回設備列表", role: .destructive) {
                            showControlCenter = false
                            session.disconnect()
                        }
                    }
                }
            }
            .navigationTitle("控制中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showControlCenter = false }
                }
            }
            .task {
                await session.refreshPrivacyAndDisplays()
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
        guard !text.isEmpty else { return }
        let bytes = Array(text.utf8)
        _ = text.withCString { cstr in
            fl_ml_send_utf8_text(cstr, UInt32(bytes.count))
        }
    }
}

// MARK: - UIKit Host Wrapper

struct StreamViewControllerWrapper: UIViewControllerRepresentable {
    @ObservedObject var session: StreamSessionManager
    @ObservedObject var store: HostStore
    let toggleKeyboardToken: Int
    let resetZoomToken: Int
    let onOpenControlCenter: () -> Void

    func makeUIViewController(context: Context) -> StreamViewController {
        let vc = StreamViewController(session: session, store: store, onOpenControlCenter: onOpenControlCenter)
        return vc
    }

    func updateUIViewController(_ uiViewController: StreamViewController, context: Context) {
        uiViewController.syncSettings(
            toggleKeyboardToken: toggleKeyboardToken,
            resetZoomToken: resetZoomToken
        )
    }
}

final class StreamViewController: UIViewController, UIGestureRecognizerDelegate {
    private let session: StreamSessionManager
    private let store: HostStore
    private let onOpenControlCenter: () -> Void

    private let videoCanvas = UIView()
    private let orbButton = UIButton(type: .custom)
    private let keyboardView = VirtualKeyboardOverlayView()
    private let dockButton = UIButton(type: .system)
    private var shortcutButtons: [String: UIButton] = [:]

    private var keyboardVisible = false
    private var lastToggleToken = 0
    private var lastResetZoomToken = 0

    // Zoom & pan state
    private var currentZoom: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    private var trackpadAccumX: CGFloat = 0
    private var trackpadAccumY: CGFloat = 0
    private var trackpadDragging = false
    private var directDragging = false

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init(session: StreamSessionManager, store: HostStore, onOpenControlCenter: @escaping () -> Void) {
        self.session = session
        self.store = store
        self.onOpenControlCenter = onOpenControlCenter
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true

        videoCanvas.frame = view.bounds
        videoCanvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoCanvas.backgroundColor = .black
        view.addSubview(videoCanvas)

        session.videoLayer.displayLayer.frame = videoCanvas.bounds
        videoCanvas.layer.addSublayer(session.videoLayer.displayLayer)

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

    func syncSettings(toggleKeyboardToken: Int, resetZoomToken: Int) {
        if toggleKeyboardToken != lastToggleToken {
            lastToggleToken = toggleKeyboardToken
            toggleKeyboard()
        }
        if resetZoomToken != lastResetZoomToken {
            lastResetZoomToken = resetZoomToken
            resetZoom()
        }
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
        longPress.minimumPressDuration = 0.42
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

        tap1.require(toFail: tap2)
        tap2.require(toFail: tap3)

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
        return (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer) ||
               (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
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
        if store.settings.touchMode == .trackpad {
            _ = fl_ml_send_mouse_button(0x07, 0x03) // BUTTON_RIGHT = 3
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                _ = fl_ml_send_mouse_button(0x08, 0x03)
            }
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
            switch g.state {
            case .began:
                haptic.impactOccurred()
                trackpadDragging = true
                _ = fl_ml_send_mouse_button(0x07, 0x01)
            case .ended, .cancelled:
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
        let delta = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        if currentZoom > 1.05 {
            panOffset.x += delta.x
            panOffset.y += delta.y
            applyVideoTransform()
        } else {
            let scrollAmount = Int16(clamping: Int((delta.y * 4.5).rounded()))
            if scrollAmount != 0 {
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
        if g.state == .changed {
            currentZoom = max(1.0, min(4.0, currentZoom * g.scale))
            g.scale = 1.0
            if currentZoom <= 1.02 {
                currentZoom = 1.0
                panOffset = .zero
            }
            applyVideoTransform()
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
        orbButton.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        orbButton.layer.borderWidth = 1.5
        orbButton.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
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
