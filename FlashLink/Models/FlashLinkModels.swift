// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftUI

enum RemoteConnectionMode: String, Codable, CaseIterable, Identifiable {
    case autoLanThenWan = "auto"
    case wanSignalingOnly = "wan_signal"
    case directIpOrTailscale = "direct"
    case wssTunnel = "wss_tunnel"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .autoLanThenWan: return "自動（區網優先 → FlashLink 跨網 P2P/TURN）"
        case .wanSignalingOnly: return "強制 FlashLink 跨網（信令 P2P / TURN）"
        case .directIpOrTailscale: return "指定 IP / Tailscale / DDNS 直連"
        case .wssTunnel: return "Cloudflare / WSS 公網隧道"
        }
    }
}

struct TurnConfig: Codable, Equatable {
    var host: String = ""
    var port: Int = 3478
    var username: String = ""
    var password: String = ""
    var enabled: Bool = false
    var relayOnly: Bool = false
}

struct SignalProfile: Codable, Equatable {
    var url: String
    var stun: String
    var stunAlternate: String?
    var certSha256: String
    var caPem: String?

    var parsedEndpoint: (host: String, port: Int, pathPrefix: String)? {
        guard let u = URL(string: url), let h = u.host else { return nil }
        let p = u.port ?? 443
        return (h, p, u.path)
    }
}

struct HostRecord: Codable, Identifiable, Equatable {
    var id: String // 64-char SHA-256 hex of host cert
    var name: String
    var uuid: String = ""
    var lanAddress: String = ""       // e.g. 192.168.1.50
    var directAddress: String = ""    // e.g. 100.64.0.10 or pc.example.org
    var basePort: Int = 47989
    var directPort: Int = 47989
    var wssTunnelUrl: String = ""     // e.g. wss://xxxx.trycloudflare.com
    var wssAccessToken: String = ""
    var remoteMode: RemoteConnectionMode = .autoLanThenWan
    var paired: Bool = false
    var serverCertPem: String = ""
    var customSignalJson: String = ""
    var useCustomSignal: Bool = false
    var turn: TurnConfig = TurnConfig()
    var lastRouteLabel: String = ""
    var isOnlineOnLan: Bool = false
    var fileTransferPort: Int = 47995
    var fileTransferToken: String = ""

    enum CodingKeys: String, CodingKey {
        case id, name, uuid, lanAddress, directAddress, basePort, directPort
        case wssTunnelUrl, wssAccessToken, remoteMode, paired, serverCertPem
        case customSignalJson, useCustomSignal, turn, lastRouteLabel
        case fileTransferPort, fileTransferToken
    }

    init(
        id: String,
        name: String,
        uuid: String = "",
        lanAddress: String = "",
        directAddress: String = "",
        basePort: Int = 47989,
        directPort: Int = 47989,
        wssTunnelUrl: String = "",
        wssAccessToken: String = "",
        remoteMode: RemoteConnectionMode = .autoLanThenWan,
        paired: Bool = false,
        serverCertPem: String = "",
        customSignalJson: String = "",
        useCustomSignal: Bool = false,
        turn: TurnConfig = TurnConfig(),
        lastRouteLabel: String = "",
        isOnlineOnLan: Bool = false,
        fileTransferPort: Int = 47995,
        fileTransferToken: String = ""
    ) {
        self.id = id
        self.name = name
        self.uuid = uuid
        self.lanAddress = lanAddress
        self.directAddress = directAddress
        self.basePort = basePort
        self.directPort = directPort
        self.wssTunnelUrl = wssTunnelUrl
        self.wssAccessToken = wssAccessToken
        self.remoteMode = remoteMode
        self.paired = paired
        self.serverCertPem = serverCertPem
        self.customSignalJson = customSignalJson
        self.useCustomSignal = useCustomSignal
        self.turn = turn
        self.lastRouteLabel = lastRouteLabel
        self.isOnlineOnLan = isOnlineOnLan
        self.fileTransferPort = fileTransferPort
        self.fileTransferToken = fileTransferToken
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        uuid = try c.decodeIfPresent(String.self, forKey: .uuid) ?? ""
        lanAddress = try c.decodeIfPresent(String.self, forKey: .lanAddress) ?? ""
        directAddress = try c.decodeIfPresent(String.self, forKey: .directAddress) ?? ""
        basePort = try c.decodeIfPresent(Int.self, forKey: .basePort) ?? 47989
        directPort = try c.decodeIfPresent(Int.self, forKey: .directPort) ?? 47989
        wssTunnelUrl = try c.decodeIfPresent(String.self, forKey: .wssTunnelUrl) ?? ""
        wssAccessToken = try c.decodeIfPresent(String.self, forKey: .wssAccessToken) ?? ""
        remoteMode = try c.decodeIfPresent(RemoteConnectionMode.self, forKey: .remoteMode) ?? .autoLanThenWan
        paired = try c.decodeIfPresent(Bool.self, forKey: .paired) ?? false
        serverCertPem = try c.decodeIfPresent(String.self, forKey: .serverCertPem) ?? ""
        customSignalJson = try c.decodeIfPresent(String.self, forKey: .customSignalJson) ?? ""
        useCustomSignal = try c.decodeIfPresent(Bool.self, forKey: .useCustomSignal) ?? false
        turn = try c.decodeIfPresent(TurnConfig.self, forKey: .turn) ?? TurnConfig()
        lastRouteLabel = try c.decodeIfPresent(String.self, forKey: .lastRouteLabel) ?? ""
        isOnlineOnLan = false
        fileTransferPort = try c.decodeIfPresent(Int.self, forKey: .fileTransferPort) ?? 47995
        fileTransferToken = try c.decodeIfPresent(String.self, forKey: .fileTransferToken) ?? ""
    }
}

enum ResolutionPreset: String, Codable, CaseIterable, Identifiable {
    case p720 = "720p"
    case p1080 = "1080p"
    case p1440 = "1440p"
    case native = "native"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .p720: return "720p (1280×720)"
        case .p1080: return "1080p (1920×1080)"
        case .p1440: return "1440p (2560×1440)"
        case .native: return "本機螢幕比例"
        }
    }

    func dimensions(screenBounds: CGSize) -> (width: Int, height: Int) {
        switch self {
        case .p720: return (1280, 720)
        case .p1080: return (1920, 1080)
        case .p1440: return (2560, 1440)
        case .native:
            let w = max(screenBounds.width, screenBounds.height)
            let h = min(screenBounds.width, screenBounds.height)
            let scale = UIScreen.main.scale
            var pxW = Int((w * scale).rounded())
            var pxH = Int((h * scale).rounded())
            if pxW > 2560 {
                let ratio = 2560.0 / Double(pxW)
                pxW = 2560
                pxH = Int((Double(pxH) * ratio).rounded())
            }
            // Ensure even dimensions for hardware encoders
            pxW = max(1280, (pxW / 2) * 2)
            pxH = max(720, (pxH / 2) * 2)
            return (pxW, pxH)
        }
    }
}

enum AudioRouteMode: String, Codable, CaseIterable, Identifiable {
    case both = "both"
    case controller = "controller"
    case host = "host"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .both: return "雙端同時播放"
        case .controller: return "僅手機播放"
        case .host: return "僅電腦播放"
        }
    }
}

enum AudioAfterDisconnect: String, Codable, CaseIterable, Identifiable {
    case follow = "sync"
    case keepMute = "mute"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .follow: return "跟隨手機最後音量"
        case .keepMute: return "保持電腦靜音"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "mute", "keep_mute": self = .keepMute
        default: self = .follow
        }
    }
}

enum TouchControlMode: String, Codable, CaseIterable, Identifiable {
    case directTouch = "direct"
    case trackpad = "trackpad"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .directTouch: return "直接觸控"
        case .trackpad: return "全螢幕觸控板"
        }
    }
}

enum ThemePreset: String, Codable, CaseIterable, Identifiable {
    case sakura = "sakura"
    case ocean = "ocean"
    case mint = "mint"
    case amber = "amber"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sakura: return "櫻粉"
        case .ocean: return "晴藍"
        case .mint: return "薄荷"
        case .amber: return "琥珀"
        }
    }

    var accentColor: Color {
        switch self {
        case .sakura: return Color(red: 0.88, green: 0.40, blue: 0.60)
        case .ocean: return Color(red: 0.29, green: 0.55, blue: 0.88)
        case .mint: return Color(red: 0.18, green: 0.68, blue: 0.50)
        case .amber: return Color(red: 0.90, green: 0.58, blue: 0.18)
        }
    }
}

struct GamepadControlPos: Codable, Equatable {
    var normX: Double
    var normY: Double
}

struct DesktopInfo: Equatable {
    let width: Int
    let height: Int
    let isVirtual: Bool
    let availableModes: [(width: Int, height: Int)]

    static func == (lhs: DesktopInfo, rhs: DesktopInfo) -> Bool {
        lhs.width == rhs.width && lhs.height == rhs.height && lhs.isVirtual == rhs.isVirtual
    }

    var displayLabel: String {
        "\(isVirtual ? "防窺虛擬屏" : "實體主螢幕") \(width)×\(height)"
    }
}

struct StreamSettings: Codable, Equatable {
    var resolution: ResolutionPreset = .p1080
    var fps: Int = 60
    var bitrateKbps: Int = 20000
    var autoBitrate: Bool = false
    var preferHevc: Bool = true
    var matchPrivacyResolution: Bool = true
    var audioRoute: AudioRouteMode = .both
    var audioAfter: AudioAfterDisconnect = .follow
    var touchMode: TouchControlMode = .directTouch
    var trackpadSensitivity: Double = 1.2
    var showSystemCursor: Bool = true
    var showStatsHud: Bool = true
    var showPinnedShortcuts: Bool = true
    var showVirtualGamepad: Bool = false
    var theme: ThemePreset = .sakura
    var orbNormX: Double = 0.06
    var orbNormY: Double = 0.22
    var gamepadLayout: [String: GamepadControlPos] = [:]

    init() {}

    enum CodingKeys: String, CodingKey {
        case resolution, fps, bitrateKbps, autoBitrate, preferHevc, matchPrivacyResolution
        case audioRoute, audioAfter
        case touchMode, trackpadSensitivity, showSystemCursor, showStatsHud
        case showPinnedShortcuts, showVirtualGamepad, theme, orbNormX, orbNormY
        case gamepadLayout
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resolution = try c.decodeIfPresent(ResolutionPreset.self, forKey: .resolution) ?? .p1080
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 60
        bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? 20000
        autoBitrate = try c.decodeIfPresent(Bool.self, forKey: .autoBitrate) ?? false
        preferHevc = try c.decodeIfPresent(Bool.self, forKey: .preferHevc) ?? true
        matchPrivacyResolution = try c.decodeIfPresent(Bool.self, forKey: .matchPrivacyResolution) ?? true
        audioRoute = try c.decodeIfPresent(AudioRouteMode.self, forKey: .audioRoute) ?? .both
        audioAfter = try c.decodeIfPresent(AudioAfterDisconnect.self, forKey: .audioAfter) ?? .follow
        touchMode = try c.decodeIfPresent(TouchControlMode.self, forKey: .touchMode) ?? .directTouch
        trackpadSensitivity = try c.decodeIfPresent(Double.self, forKey: .trackpadSensitivity) ?? 1.2
        showSystemCursor = try c.decodeIfPresent(Bool.self, forKey: .showSystemCursor) ?? true
        showStatsHud = try c.decodeIfPresent(Bool.self, forKey: .showStatsHud) ?? true
        showPinnedShortcuts = try c.decodeIfPresent(Bool.self, forKey: .showPinnedShortcuts) ?? true
        showVirtualGamepad = try c.decodeIfPresent(Bool.self, forKey: .showVirtualGamepad) ?? false
        theme = try c.decodeIfPresent(ThemePreset.self, forKey: .theme) ?? .sakura
        orbNormX = try c.decodeIfPresent(Double.self, forKey: .orbNormX) ?? 0.06
        orbNormY = try c.decodeIfPresent(Double.self, forKey: .orbNormY) ?? 0.22
        gamepadLayout = try c.decodeIfPresent([String: GamepadControlPos].self, forKey: .gamepadLayout) ?? [:]
    }
}

enum GameLauncherKind: String, Codable, CaseIterable, Identifiable {
    case steamBigPicture = "steam_bp"
    case steamAppId = "steam_app"
    case exePath = "exe_path"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .steamBigPicture: return "Steam 介面"
        case .steamAppId: return "Steam 遊戲 (AppID)"
        case .exePath: return "本機程式 / 遊戲 (.exe)"
        }
    }
}

struct GameLauncherItem: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var kind: GameLauncherKind
    var target: String // e.g. "steam://open/bigpicture", "1245620", or "D:\Games\game.exe"
    var icon: String = "gamecontroller.fill"

    var runCommand: String {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .steamBigPicture:
            return trimmed.isEmpty ? "steam://open/bigpicture" : trimmed
        case .steamAppId:
            if trimmed.lowercased().hasPrefix("steam://") { return trimmed }
            return "steam://rungameid/\(trimmed)"
        case .exePath:
            if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") { return trimmed }
            return trimmed.contains(" ") ? "\"\(trimmed)\"" : trimmed
        }
    }

    static let defaults: [GameLauncherItem] = [
        GameLauncherItem(id: "steam-bp", name: "Steam 大螢幕", kind: .steamBigPicture, target: "steam://open/bigpicture", icon: "sparkles.tv.fill"),
        GameLauncherItem(id: "steam-lib", name: "Steam 遊戲庫", kind: .steamBigPicture, target: "steam://open/games", icon: "square.grid.2x2.fill"),
    ]
}

struct CustomShortcutKey: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var label: String
    var keyCodes: [Int16]
    var modifiers: Int8 // bitmask: 1=Shift, 2=Ctrl, 4=Alt, 8=Meta/Win
    var pinned: Bool = false
    var normX: Double = 0.86
    var normY: Double = 0.55

    static let defaults: [CustomShortcutKey] = [
        CustomShortcutKey(id: "space", label: "Space", keyCodes: [0x20], modifiers: 0, pinned: true, normX: 0.88, normY: 0.78),
        CustomShortcutKey(id: "enter", label: "Enter", keyCodes: [0x0D], modifiers: 0, pinned: true, normX: 0.88, normY: 0.64),
        CustomShortcutKey(id: "esc", label: "Esc", keyCodes: [0x1B], modifiers: 0, pinned: true, normX: 0.10, normY: 0.14),
        CustomShortcutKey(id: "ctrl_skip", label: "Ctrl", keyCodes: [0x11], modifiers: 2, pinned: false, normX: 0.88, normY: 0.50),
        CustomShortcutKey(id: "pgdn", label: "PgDn", keyCodes: [0x22], modifiers: 0, pinned: false, normX: 0.76, normY: 0.78),
        CustomShortcutKey(id: "save", label: "Ctrl+S", keyCodes: [0x53], modifiers: 2, pinned: false, normX: 0.76, normY: 0.64),
        CustomShortcutKey(id: "alttab", label: "Alt+Tab", keyCodes: [0x09], modifiers: 4, pinned: false, normX: 0.76, normY: 0.50),
    ]
}

struct DisplayInfo: Identifiable, Equatable {
    var id: String
    var name: String
    var isCurrent: Bool
}

enum PrivacyState: String {
    case checking = "正在確認…"
    case off = "已關閉"
    case preparing = "正在切換…"
    case on = "已開啟"
    case unavailable = "暫不可用"
    case legacy = "請更新 Windows 端"
    case leaving = "正在斷開…"
}
