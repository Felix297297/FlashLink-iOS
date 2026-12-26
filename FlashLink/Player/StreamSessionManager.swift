// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import UIKit

private final class MoonlightBridgeHolder: @unchecked Sendable {
    let videoLayer: VideoDecoderLayer
    let audioEngine: AudioPlayerEngine
    weak var session: StreamSessionManager?

    init(videoLayer: VideoDecoderLayer, audioEngine: AudioPlayerEngine, session: StreamSessionManager) {
        self.videoLayer = videoLayer
        self.audioEngine = audioEngine
        self.session = session
    }
}

nonisolated(unsafe) private var gBridgeHolder: MoonlightBridgeHolder?

@MainActor
final class StreamSessionManager: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case pairing(code: String)
        case streaming
        case reconnecting(String)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var routeLabel: String = ""
    @Published var rttMs: Int = 0
    @Published var rttVarianceMs: Int = 0
    @Published var currentFps: Int = 0
    @Published var currentBitrateKbps: Int = 20000
    @Published var activeTargetBitrateKbps: Int = 20000
    @Published var currentStreamFps: Int = 60
    @Published var currentResolution: ResolutionPreset = .p1080
    @Published var privacyState: PrivacyState = .checking
    @Published var privacyReason: String = ""
    @Published var desktopRestricted: Bool = false
    @Published var desktopInfo: DesktopInfo?
    @Published var displays: [DisplayInfo] = []
    @Published var displayNotice: String = ""

    let videoLayer = VideoDecoderLayer()
    let audioEngine = AudioPlayerEngine()

    private let store = HostStore.shared
    private(set) var activeHost: HostRecord?
    private var activeConnectIp: String = ""
    private var activeBasePort: Int = 47989
    private var wanClient: WanRouteClient?
    private var wssBridge: WssTunnelBridge?
    private var controlLease: FlashLinkControlLease?
    private var statsTimer: Timer?
    private var userCancelled = false
    private var settingReqId: UInt32 = 1
    private var pendingSettingCallbacks: [UInt32: (UInt32, UInt32) -> Void] = [:]
    private var connectResume: ((Result<Void, Error>) -> Void)?
    private var pendingGameToLaunch: GameLauncherItem?
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private var bgObservers: [NSObjectProtocol] = []
    private var autoBitrateTickCount: Int = 0
    private var autoBitrateHealthyWindows: Int = 0

    init() {
        let s = store.settings
        currentBitrateKbps = s.bitrateKbps
        activeTargetBitrateKbps = s.bitrateKbps
        currentStreamFps = s.fps
        currentResolution = s.resolution

        let bgObs = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleAppDidEnterBackground() }
        }
        let fgObs = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleAppWillEnterForeground() }
        }
        bgObservers = [bgObs, fgObs]
    }

    private func handleAppDidEnterBackground() {
        guard case .streaming = phase else { return }
        if bgTaskId == .invalid {
            bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "FlashLinkStreamKeepAlive") { [weak self] in
                Task { @MainActor in
                    guard let self, self.bgTaskId != .invalid else { return }
                    UIApplication.shared.endBackgroundTask(self.bgTaskId)
                    self.bgTaskId = .invalid
                }
            }
        }
    }

    private func handleAppWillEnterForeground() {
        if bgTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskId)
            bgTaskId = .invalid
        }
        if case .streaming = phase {
            audioEngine.resumeIfNeeded()
        } else if !userCancelled, case .failed = phase, let host = activeHost {
            phase = .reconnecting("返回前景，正在自動恢復連線…")
            Task {
                await runConnectFlow(host: host, allowReconnect: true)
            }
        }
    }

    func connect(host: HostRecord, launchGame: GameLauncherItem? = nil) {
        guard case .idle = phase else { return }
        userCancelled = false
        activeHost = host
        pendingGameToLaunch = launchGame
        let s = store.settings
        currentBitrateKbps = s.bitrateKbps
        activeTargetBitrateKbps = s.bitrateKbps
        currentStreamFps = s.fps
        currentResolution = s.resolution
        desktopRestricted = false
        desktopInfo = nil

        Task {
            await runConnectFlow(host: host, allowReconnect: true)
        }
    }

    func disconnect(lockScreenOnPrivacy: Bool? = nil) {
        userCancelled = true
        statsTimer?.invalidate()
        statsTimer = nil

        let lease = controlLease
        controlLease = nil
        let wanToClose = wanClient
        wanClient = nil
        let wssToStop = wssBridge
        wssBridge = nil

        fl_ml_stop()
        audioEngine.stop()
        videoLayer.reset()

        Task.detached {
            if let lock = lockScreenOnPrivacy {
                await lease?.leavePrivacy(lockScreen: lock)
            }
            lease?.stop(ended: true)
            wanToClose?.close()
            wssToStop?.stop()
        }

        phase = .idle
    }

    // MARK: - Connection & Reconnect Flow

    private func runConnectFlow(host: HostRecord, allowReconnect: Bool) async {
        var record = host
        do {
            var connectIp = ""
            var connectPort = record.basePort
            var isRemote = false

            switch record.remoteMode {
            case .wssTunnel:
                guard !record.wssTunnelUrl.isEmpty else {
                    throw WanRouteError.failed("尚未填入 Cloudflare / WSS 隧道網址。")
                }
                phase = .connecting("正在連線 Cloudflare / WSS 公網隧道…")
                let bridge = WssTunnelBridge(tunnelUrl: record.wssTunnelUrl, accessToken: record.wssAccessToken, basePort: record.basePort)
                wssBridge = bridge
                let ep = try await bridge.start()
                connectIp = ep.host
                connectPort = ep.basePort
                routeLabel = "Cloudflare WSS 隧道"
                isRemote = true

            case .directIpOrTailscale:
                let addr = !record.directAddress.isEmpty ? record.directAddress : record.lanAddress
                guard !addr.isEmpty else {
                    throw WanRouteError.failed("請先設定電腦的 Tailscale IP 或 DDNS 位址。")
                }
                connectIp = addr
                connectPort = record.directPort > 0 ? record.directPort : record.basePort
                routeLabel = "指定 IP / Tailscale 直連"
                isRemote = true

            case .wanSignalingOnly:
                guard record.paired, !record.serverCertPem.isEmpty else {
                    throw WanRouteError.failed("跨網連線前請先在同一區域網路完成一次配對。")
                }
                phase = .connecting("正在初始化跨網 P2P / TURN…")
                let wan = WanRouteClient(hostRecord: record, store: store)
                wanClient = wan
                let ep = try await wan.open { [weak self] msg in
                    Task { @MainActor in self?.phase = .connecting(msg) }
                }
                connectIp = ep.host
                connectPort = ep.basePort
                routeLabel = wan.selectedRouteLabel
                isRemote = true

            case .autoLanThenWan:
                phase = .connecting("正在探索區域網路電腦…")
                if let lanFound = try? await LanDiscovery.scan(targetAddress: record.lanAddress.isEmpty ? nil : record.lanAddress, timeoutMs: 1200)
                    .first(where: { $0.id == record.id }) {
                    connectIp = lanFound.address
                    connectPort = lanFound.basePort
                    record.lanAddress = lanFound.address
                    routeLabel = "區網直連"
                    isRemote = false
                } else if !record.lanAddress.isEmpty,
                          let lanFound2 = try? await LanDiscovery.scan(timeoutMs: 1200).first(where: { $0.id == record.id }) {
                    connectIp = lanFound2.address
                    connectPort = lanFound2.basePort
                    record.lanAddress = lanFound2.address
                    routeLabel = "區網直連"
                    isRemote = false
                } else if !record.directAddress.isEmpty {
                    phase = .connecting("正在嘗試指定 / Tailscale 位址…")
                    connectIp = record.directAddress
                    connectPort = record.directPort > 0 ? record.directPort : record.basePort
                    routeLabel = "Tailscale / 公網直連"
                    isRemote = true
                } else if record.paired, !record.serverCertPem.isEmpty {
                    phase = .connecting("區網未找到，切換至 FlashLink 跨網連線…")
                    let wan = WanRouteClient(hostRecord: record, store: store)
                    wanClient = wan
                    let ep = try await wan.open { [weak self] msg in
                        Task { @MainActor in self?.phase = .connecting(msg) }
                    }
                    connectIp = ep.host
                    connectPort = ep.basePort
                    routeLabel = wan.selectedRouteLabel
                    isRemote = true
                } else {
                    throw WanRouteError.failed("找不到電腦。請確認兩端在同一個 Wi-Fi 區網完成首次配對，或在進階設定填入 Tailscale / WSS 位址。")
                }
            }

            if userCancelled { return }
            activeConnectIp = connectIp
            activeBasePort = connectPort

            let http = MoonlightHttpClient(
                host: connectIp,
                basePort: connectPort,
                uniqueId: store.uniqueId,
                serverCertSha256: record.id,
                clientCertPem: store.clientCertPem,
                clientKeyPem: store.clientKeyPem
            )

            // Check pairing or perform FlashLink Consent Pairing on LAN
            var authedInfo: ServerInfo?
            if record.paired && !record.serverCertPem.isEmpty {
                phase = .connecting("正在驗證配對憑證…")
                authedInfo = try? await http.getAuthenticatedServerInfo()
            }

            if authedInfo == nil || authedInfo?.pairStatus != 1 {
                if record.remoteMode == .wanSignalingOnly {
                    throw PairingError.rejected("電腦已取消授權，請回到同一區域網路重新配對。")
                }
                phase = .connecting("正在向電腦發送加密授權請求…")
                let pairing = FlashLinkPairingClient(host: connectIp, basePort: connectPort, targetCertSha256: record.id, store: store)
                let pairedResult = try await pairing.pair { [weak self] code in
                    Task { @MainActor in self?.phase = .pairing(code: code) }
                }
                record.paired = true
                record.serverCertPem = pairedResult.serverCertPem
                record.uuid = pairedResult.uuid
                authedInfo = try await http.getAuthenticatedServerInfo()
            }

            guard let info = authedInfo, info.pairStatus == 1 else {
                throw PairingError.rejected("電腦尚未完成授權。")
            }
            record.lastRouteLabel = routeLabel
            store.upsertHost(record)
            activeHost = record

            if userCancelled { return }
            phase = .connecting("正在讀取桌面串流資訊…")
            let apps = try await http.getAppList()
            guard let desktopApp = apps.first(where: { $0.title == "Desktop" }) ?? apps.first else {
                throw MoonlightHttpError.missingApp("電腦未提供 Desktop 桌面應用。")
            }

            // Prepare Audio & Control Lease
            let lease = FlashLinkControlLease(
                host: connectIp,
                basePort: connectPort,
                serverCertSha256: record.id,
                routeMode: store.settings.audioRoute,
                afterPolicy: store.settings.audioAfter,
                store: store
            )
            self.controlLease = lease
            self.desktopRestricted = false
            lease.onDesktopRestrictedChanged = { [weak self] restricted in
                Task { @MainActor in
                    self?.desktopRestricted = restricted
                }
            }
            let audioCaps = await lease.queryAudioCapability()
            let managedAudio = audioCaps >= 2
            lease.startHeartbeat(managedAudio: managedAudio)
            audioEngine.setLocalMuted(store.settings.audioRoute == .host)

            // If Windows is still switching back from Privacy Black-Screen, wait briefly for display to settle
            let initialPrivacy = await lease.queryPrivacy().0
            if initialPrivacy == .leaving || initialPrivacy == .preparing {
                phase = .connecting("正在等待電腦螢幕切換完成…")
                for _ in 0..<8 {
                    if userCancelled { return }
                    try? await Task.sleep(nanoseconds: 650_000_000)
                    let st = await lease.queryPrivacy().0
                    if st != .leaving && st != .preparing { break }
                }
            }

            // Launch Desktop (with automatic cancel + fresh launch fallback if a stale session was stuck)
            phase = .connecting("正在啟動 Windows 桌面串流…")
            let dims = currentResolution.dimensions(screenBounds: UIScreen.main.bounds.size)
            let localAudioPlayMode = managedAudio ? 1 : (store.settings.audioRoute == .both ? 1 : 0)

            func attemptLaunchAndStart(resumeExisting: Bool) async throws {
                var riKeyBytes = [UInt8](repeating: 0, count: 16)
                _ = SecRandomCopyBytes(kSecRandomDefault, 16, &riKeyBytes)
                let riKeyHex = FlashLinkPairingClient.hex(riKeyBytes).uppercased()
                let riKeyId = UInt32.random(in: 1...UInt32(Int32.max))
                var riIvBytes = [UInt8](repeating: 0, count: 16)
                var idBE = riKeyId.bigEndian
                withUnsafeBytes(of: &idBE) { ptr in
                    riIvBytes[0] = ptr[0]; riIvBytes[1] = ptr[1]; riIvBytes[2] = ptr[2]; riIvBytes[3] = ptr[3]
                }

                let rtspUrl = try await http.launchOrResumeDesktop(
                    appId: desktopApp.id,
                    isRunningSameApp: resumeExisting,
                    width: dims.width,
                    height: dims.height,
                    fps: currentStreamFps,
                    localAudioPlayMode: localAudioPlayMode,
                    riKeyHex: riKeyHex,
                    riKeyId: riKeyId
                )

                let effectiveRtspUrl: String
                if connectIp == "127.0.0.1", var comps = URLComponents(string: rtspUrl) {
                    comps.host = "127.0.0.1"
                    effectiveRtspUrl = comps.string ?? rtspUrl
                } else {
                    effectiveRtspUrl = rtspUrl
                }

                if userCancelled { return }
                try await startMoonlight(
                    address: connectIp,
                    appVersion: info.appVersion,
                    gfeVersion: info.gfeVersion,
                    rtspUrl: effectiveRtspUrl,
                    serverCodecModeSupport: info.codecSupport,
                    width: dims.width,
                    height: dims.height,
                    fps: currentStreamFps,
                    bitrateKbps: currentBitrateKbps,
                    preferHevc: store.settings.preferHevc,
                    isRemote: isRemote,
                    riKey: riKeyBytes,
                    riIv: riIvBytes
                )
            }

            let wasRunning = (info.currentGame == desktopApp.id)
            do {
                try await attemptLaunchAndStart(resumeExisting: wasRunning)
            } catch {
                if !userCancelled {
                    fl_ml_stop()
                    phase = .connecting("正在重設工作階段並重新啟動串流…")
                    try? await http.cancelApp()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    try await attemptLaunchAndStart(resumeExisting: false)
                } else {
                    throw error
                }
            }

            lease.markLive()
            startStatsLoop()
            await refreshPrivacyAndDisplays()
            phase = .streaming
            if let game = pendingGameToLaunch {
                pendingGameToLaunch = nil
                Task {
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    await self.launchGameShortcut(game)
                }
            }
        } catch {
            if userCancelled {
                phase = .idle
                return
            }
            cleanupConnectionOnly()
            if allowReconnect && record.paired && error.localizedDescription.contains("逾時") {
                phase = .failed(error.localizedDescription)
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func cleanupConnectionOnly() {
        statsTimer?.invalidate()
        statsTimer = nil
        let lease = controlLease
        controlLease = nil
        DispatchQueue.global().async { lease?.stop(ended: false) }
        fl_ml_stop()
        audioEngine.stop()
        videoLayer.reset()
        wanClient?.close()
        wanClient = nil
        wssBridge?.stop()
        wssBridge = nil
    }

    private func startMoonlight(address: String,
                                appVersion: String,
                                gfeVersion: String,
                                rtspUrl: String,
                                serverCodecModeSupport: Int,
                                width: Int,
                                height: Int,
                                fps: Int,
                                bitrateKbps: Int,
                                preferHevc: Bool,
                                isRemote: Bool,
                                riKey: [UInt8],
                                riIv: [UInt8]) async throws {
        gBridgeHolder = MoonlightBridgeHolder(videoLayer: videoLayer, audioEngine: audioEngine, session: self)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            let resumeOnce: (Result<Void, Error>) -> Void = { result in
                DispatchQueue.main.async {
                    guard !resumed else { return }
                    resumed = true
                    self.connectResume = nil
                    cont.resume(with: result)
                }
            }
            self.connectResume = resumeOnce

            videoLayer.onFirstFrame = {
                resumeOnce(.success(()))
            }

            var cbs = fl_ml_callbacks()
            cbs.on_stage = { state, stageName, errCode, _ in
                guard let holder = gBridgeHolder else { return }
                let stage = stageName.map { String(cString: $0) } ?? ""
                if state == 2 {
                    let detail = fl_ml_last_error().map { String(cString: $0) } ?? "\(stage)：\(errCode)"
                    DispatchQueue.main.async {
                        holder.session?.connectResume?(.failure(WanRouteError.failed("串流階段失敗（\(detail)）")))
                    }
                } else if state == 3 {
                    DispatchQueue.main.async {
                        holder.session?.connectResume?(.success(()))
                    }
                } else if state == 4 {
                    DispatchQueue.main.async {
                        holder.session?.handleUnexpectedTermination(code: Int(errCode))
                    }
                }
            }
            cbs.on_video_setup = { fmt, w, h, f, _ in
                gBridgeHolder?.videoLayer.configure(videoFormat: fmt, width: w, height: h, fps: f)
            }
            cbs.on_video_frame = { bytes, len, frameType, _, _ in
                guard let holder = gBridgeHolder, let bytes else { return -1 }
                return holder.videoLayer.submitAnnexB(bytes: bytes, length: Int(len), frameType: frameType)
            }
            cbs.on_audio_setup = { sr, ch, _, _ in
                gBridgeHolder?.audioEngine.configure(sampleRate: sr, channels: ch)
            }
            cbs.on_audio_pcm = { pcm, frames, ch, _ in
                guard let holder = gBridgeHolder, let pcm else { return }
                holder.audioEngine.enqueuePCM(samples: pcm, frameCount: Int(frames), channels: Int(ch))
            }
            cbs.on_setting = { kind, reqId, status, value, _ in
                guard let holder = gBridgeHolder else { return }
                DispatchQueue.main.async {
                    guard let mgr = holder.session else { return }
                    if let cb = mgr.pendingSettingCallbacks.removeValue(forKey: reqId) {
                        cb(status, value)
                    }
                    if status == 0 {
                        switch kind {
                        case 0:
                            mgr.activeTargetBitrateKbps = Int(value)
                            if !mgr.store.settings.autoBitrate {
                                mgr.currentBitrateKbps = Int(value)
                            }
                        case 1: mgr.currentStreamFps = Int(value)
                        default: break
                        }
                    }
                }
            }

            DispatchQueue.global(qos: .userInitiated).async {
                let rc = riKey.withUnsafeBufferPointer { kPtr in
                    riIv.withUnsafeBufferPointer { ivPtr in
                        fl_ml_start(
                            address,
                            appVersion,
                            gfeVersion.isEmpty ? nil : gfeVersion,
                            rtspUrl,
                            Int32(serverCodecModeSupport),
                            Int32(width),
                            Int32(height),
                            Int32(fps),
                            Int32(bitrateKbps),
                            preferHevc ? 1 : 0,
                            isRemote ? 1 : 0,
                            kPtr.baseAddress,
                            ivPtr.baseAddress,
                            &cbs
                        )
                    }
                }
                if rc != 0 {
                    let detail = fl_ml_last_error().map { String(cString: $0) } ?? ""
                    let suffix = detail.isEmpty ? "碼 \(rc)" : "\(detail)"
                    resumeOnce(.failure(WanRouteError.failed("無法啟動 Moonlight 串流引擎（\(suffix)）")))
                }
            }
        }
    }

    private func handleUnexpectedTermination(code: Int) {
        guard !userCancelled, case .streaming = phase, let host = activeHost else { return }
        cleanupConnectionOnly()
        phase = .reconnecting("連線中斷（\(code)），正在自動重連…")
        Task {
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline && !userCancelled {
                await runConnectFlow(host: host, allowReconnect: false)
                if case .streaming = phase { return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            if !userCancelled && phase != .streaming {
                phase = .failed("網路連線已中斷，自動重連逾時。")
            }
        }
    }

    private func startStatsLoop() {
        statsTimer?.invalidate()
        autoBitrateTickCount = 0
        autoBitrateHealthyWindows = 0
        activeTargetBitrateKbps = currentBitrateKbps
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var rtt: UInt32 = 0
                var variance: UInt32 = 0
                if fl_ml_get_rtt_ms(&rtt, &variance) == 0 {
                    self.rttMs = Int(rtt)
                    self.rttVarianceMs = Int(variance)
                }
                self.currentFps = self.videoLayer.currentFps()
                self.evaluateAutoBitrateTick()
            }
        }
    }

    private func evaluateAutoBitrateTick() {
        guard store.settings.autoBitrate, case .streaming = phase else { return }
        autoBitrateTickCount += 1
        // Evaluate every 2.0 seconds (4 ticks @ 0.5s)
        guard autoBitrateTickCount % 4 == 0 else { return }

        let cap = max(2000, currentBitrateKbps)
        let floor = min(2000, cap)
        let current = max(floor, min(cap, activeTargetBitrateKbps))
        let fpsRatio = currentStreamFps > 0 ? Double(currentFps) / Double(currentStreamFps) : 1.0

        var nextTarget = current
        if rttMs >= 110 || rttVarianceMs >= 45 || (currentFps > 0 && fpsRatio < 0.72) {
            autoBitrateHealthyWindows = 0
            nextTarget = max(floor, Int(Double(current) * 0.75))
        } else if rttMs >= 70 || rttVarianceMs >= 25 || (currentFps > 0 && fpsRatio < 0.85) {
            autoBitrateHealthyWindows = 0
            nextTarget = max(floor, Int(Double(current) * 0.88))
        } else if rttMs < 55 && rttVarianceMs < 18 && (currentFps == 0 || fpsRatio >= 0.90) {
            autoBitrateHealthyWindows += 1
            if autoBitrateHealthyWindows >= 3 && current < cap {
                autoBitrateHealthyWindows = 0
                let stepped = max(current + 1000, Int(Double(current) * 1.15))
                nextTarget = min(cap, stepped)
            }
        } else {
            autoBitrateHealthyWindows = 0
        }

        // Snap to 500 kbps steps to avoid noisy micro-reconfigs
        nextTarget = max(floor, min(cap, ((nextTarget + 250) / 500) * 500))
        if abs(nextTarget - current) >= 500 {
            let id = nextReqId()
            _ = fl_ml_send_bitrate(id, UInt32(nextTarget))
            activeTargetBitrateKbps = nextTarget
        }
    }

    // MARK: - Live Controls & Host Features

    func setAutoBitrateEnabled(_ enabled: Bool) {
        store.settings.autoBitrate = enabled
        store.saveSettings()
        autoBitrateTickCount = 0
        autoBitrateHealthyWindows = 0
        if !enabled {
            let id = nextReqId()
            _ = fl_ml_send_bitrate(id, UInt32(currentBitrateKbps))
            activeTargetBitrateKbps = currentBitrateKbps
        }
    }

    func applyLiveBitrate(_ kbps: Int) {
        let id = nextReqId()
        _ = fl_ml_send_bitrate(id, UInt32(kbps))
        currentBitrateKbps = kbps
        activeTargetBitrateKbps = kbps
        autoBitrateHealthyWindows = 0
        store.settings.bitrateKbps = kbps
        store.saveSettings()
    }

    func applyLiveFps(_ fps: Int) {
        let id = nextReqId()
        _ = fl_ml_send_fps(id, UInt32(fps))
        currentStreamFps = fps
        store.settings.fps = fps
        store.saveSettings()
    }

    func applyLiveResolution(_ preset: ResolutionPreset) {
        let dims = preset.dimensions(screenBounds: UIScreen.main.bounds.size)
        let id = nextReqId()
        _ = fl_ml_send_resolution(id, UInt32(dims.width), UInt32(dims.height))
        currentResolution = preset
        store.settings.resolution = preset
        store.saveSettings()
        if privacyState == .on && store.settings.matchPrivacyResolution {
            Task {
                if let updated = await controlLease?.setVirtualDesktopResolution(width: dims.width, height: dims.height) {
                    self.desktopInfo = updated
                }
            }
        }
    }

    func applySystemCursor(visible: Bool) {
        let id = nextReqId()
        _ = fl_ml_send_cursor(id, visible ? 1 : 2)
        store.settings.showSystemCursor = visible
        store.saveSettings()
    }

    func setAudioRoute(_ route: AudioRouteMode) {
        store.settings.audioRoute = route
        store.saveSettings()
        audioEngine.setLocalMuted(route == .host)
        controlLease?.updateAudio(route: route, after: store.settings.audioAfter)
    }

    func refreshPrivacyAndDisplays() async {
        guard let lease = controlLease else { return }
        let p = await lease.queryPrivacy()
        privacyState = p.0
        privacyReason = p.1
        desktopInfo = await lease.queryDesktop()
        let d = await lease.listDisplays()
        if d.status == "ok" {
            displays = d.displays
            displayNotice = ""
        } else if d.status == "private" {
            displays = []
            displayNotice = "防窺模式使用虛擬顯示器，關閉防窺後可切換實體螢幕。"
        } else if d.status == "legacy" {
            displays = []
            displayNotice = "Windows 端版本不支援多螢幕切換。"
        } else {
            displayNotice = "暫時無法讀取顯示器清單。"
        }
    }

    func togglePrivacy(_ enable: Bool) {
        privacyState = .preparing
        Task {
            guard let lease = controlLease else { return }
            let res = await lease.setPrivacy(enabled: enable)
            privacyState = res.0
            privacyReason = res.1
            if enable && res.0 == .on && store.settings.matchPrivacyResolution {
                try? await Task.sleep(nanoseconds: 250_000_000)
                await matchPrivacyVirtualResolution()
            }
            await refreshPrivacyAndDisplays()
        }
    }

    @discardableResult
    func matchPrivacyVirtualResolution() async -> Bool {
        guard let lease = controlLease else { return false }
        let dims = currentResolution.dimensions(screenBounds: UIScreen.main.bounds.size)
        if let updated = await lease.setVirtualDesktopResolution(width: dims.width, height: dims.height) {
            desktopInfo = updated
            return true
        }
        return false
    }

    func selectDisplay(id: String) {
        Task {
            guard let lease = controlLease else { return }
            let d = await lease.selectDisplay(id: id)
            if d.status == "ok" {
                displays = d.displays
            }
        }
    }

    /// Launch a Steam game, Steam Big Picture, or local Windows .exe via Win+R -> command -> Enter.
    func launchGameShortcut(_ item: GameLauncherItem) async {
        let cmd = item.runCommand
        guard !cmd.isEmpty else { return }
        let vkLWin = Int16(bitPattern: 0x8000 | 0x5B)
        let vkR = Int16(bitPattern: 0x8000 | 0x52)
        let vkEnter = Int16(bitPattern: 0x8000 | 0x0D)

        // Win + R to open Windows Run dialog
        _ = fl_ml_send_keyboard(vkLWin, 0x03, 0x08)
        _ = fl_ml_send_keyboard(vkR, 0x03, 0x08)
        try? await Task.sleep(nanoseconds: 50_000_000)
        _ = fl_ml_send_keyboard(vkR, 0x04, 0x08)
        _ = fl_ml_send_keyboard(vkLWin, 0x04, 0x00)

        // Wait for Run dialog to gain focus
        try? await Task.sleep(nanoseconds: 340_000_000)

        // Send target path / steam:// URI
        let utf8Bytes = Array(cmd.utf8)
        _ = cmd.withCString { cstr in
            fl_ml_send_utf8_text(cstr, UInt32(utf8Bytes.count))
        }

        try? await Task.sleep(nanoseconds: 140_000_000)

        // Press Enter
        _ = fl_ml_send_keyboard(vkEnter, 0x03, 0x00)
        try? await Task.sleep(nanoseconds: 40_000_000)
        _ = fl_ml_send_keyboard(vkEnter, 0x04, 0x00)
    }

    /// Send UTF-8 text character-by-character with light pacing so Windows SendInput / IME
    /// never reorders CJK characters and full-width punctuation (e.g. "，").
    func sendTextPaced(_ text: String) {
        guard !text.isEmpty else { return }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        Task.detached(priority: .userInitiated) {
            let vkEnter = Int16(bitPattern: 0x8000 | 0x0D)
            for ch in normalized {
                if ch == "\n" {
                    _ = fl_ml_send_keyboard(vkEnter, 0x03, 0x00)
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    _ = fl_ml_send_keyboard(vkEnter, 0x04, 0x00)
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    continue
                }
                let s = String(ch)
                let bytes = Array(s.utf8)
                _ = s.withCString { cstr in
                    fl_ml_send_utf8_text(cstr, UInt32(bytes.count))
                }
                let isPunct = ch.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
                try? await Task.sleep(nanoseconds: isPunct ? 32_000_000 : 22_000_000)
            }
        }
    }

    /// Paste iPhone clipboard text directly to the active Windows input field.
    @discardableResult
    func pasteClipboardToPC() -> Bool {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return false }
        sendTextPaced(text)
        return true
    }

    private func nextReqId() -> UInt32 {
        settingReqId &+= 1
        if settingReqId == 0 { settingReqId = 1 }
        return settingReqId
    }
}
