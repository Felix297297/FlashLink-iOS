// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import UIKit

final class HostStore: ObservableObject {
    static let shared = HostStore()

    @Published var hosts: [HostRecord] = []
    @Published var settings: StreamSettings = StreamSettings()
    @Published var shortcuts: [CustomShortcutKey] = CustomShortcutKey.defaults
    @Published var games: [GameLauncherItem] = GameLauncherItem.defaults

    let appSupportDir: URL
    let clientCertURL: URL
    let clientKeyURL: URL
    private(set) var clientCertPem: String = ""
    private(set) var clientKeyPem: String = ""
    private(set) var clientFingerprint: String = ""
    let uniqueId: String

    private var hostsFile: URL { appSupportDir.appendingPathComponent("hosts.json") }
    private var settingsFile: URL { appSupportDir.appendingPathComponent("settings.json") }
    private var shortcutsFile: URL { appSupportDir.appendingPathComponent("shortcuts.json") }
    private var gamesFile: URL { appSupportDir.appendingPathComponent("games.json") }
    private var uidFile: URL { appSupportDir.appendingPathComponent("uniqueid.txt") }

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appSupportDir = base.appendingPathComponent("FlashLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)

        clientCertURL = appSupportDir.appendingPathComponent("client_cert.pem")
        clientKeyURL = appSupportDir.appendingPathComponent("client_key.pem")

        var fp = [CChar](repeating: 0, count: 65)
        if fl_crypto_ensure_identity(clientCertURL.path, clientKeyURL.path, &fp) == 0 {
            clientFingerprint = String(cString: fp)
            clientCertPem = (try? String(contentsOf: clientCertURL, encoding: .utf8)) ?? ""
            clientKeyPem = (try? String(contentsOf: clientKeyURL, encoding: .utf8)) ?? ""
        }

        let uidPath = appSupportDir.appendingPathComponent("uniqueid.txt")
        if let savedUid = try? String(contentsOf: uidPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           savedUid.count == 16 {
            uniqueId = savedUid
        } else {
            let randomHex = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
            uniqueId = String(randomHex)
            try? uniqueId.write(to: uidPath, atomically: true, encoding: .utf8)
        }

        loadAll()
    }

    static var deviceDisplayName: String {
        let model = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = model.isEmpty ? "iPhone" : model
        return String(("FlashLink iOS " + clean).prefix(60))
    }

    func defaultSignalProfile() -> SignalProfile? {
        if let bundled = Bundle.main.url(forResource: "wan-service", withExtension: "json"),
           let data = try? Data(contentsOf: bundled),
           let profile = try? JSONDecoder().decode(SignalProfile.self, from: data) {
            return profile
        }
        return nil
    }

    func activeSignalProfile(for host: HostRecord) -> SignalProfile? {
        if host.useCustomSignal,
           let data = host.customSignalJson.data(using: .utf8),
           let profile = try? JSONDecoder().decode(SignalProfile.self, from: data) {
            return profile
        }
        return defaultSignalProfile()
    }

    func upsertHost(_ record: HostRecord) {
        if let idx = hosts.firstIndex(where: { $0.id == record.id }) {
            var merged = hosts[idx]
            merged.name = record.name
            if !record.lanAddress.isEmpty { merged.lanAddress = record.lanAddress }
            if !record.directAddress.isEmpty { merged.directAddress = record.directAddress }
            if !record.wssTunnelUrl.isEmpty { merged.wssTunnelUrl = record.wssTunnelUrl }
            if !record.serverCertPem.isEmpty { merged.serverCertPem = record.serverCertPem }
            if !record.uuid.isEmpty { merged.uuid = record.uuid }
            if record.paired { merged.paired = true }
            merged.basePort = record.basePort
            merged.isOnlineOnLan = record.isOnlineOnLan
            if !record.lastRouteLabel.isEmpty { merged.lastRouteLabel = record.lastRouteLabel }
            hosts[idx] = merged
        } else {
            hosts.append(record)
        }
        saveHosts()
    }

    func updateHost(_ record: HostRecord) {
        if let idx = hosts.firstIndex(where: { $0.id == record.id }) {
            hosts[idx] = record
        } else {
            hosts.append(record)
        }
        saveHosts()
    }

    func removeHost(id: String) {
        hosts.removeAll { $0.id == id }
        saveHosts()
    }

    func saveHosts() {
        if let data = try? JSONEncoder().encode(hosts) {
            try? data.write(to: hostsFile, options: .atomic)
        }
    }

    func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: settingsFile, options: .atomic)
        }
    }

    func saveShortcuts() {
        if let data = try? JSONEncoder().encode(shortcuts) {
            try? data.write(to: shortcutsFile, options: .atomic)
        }
    }

    func saveGames() {
        if let data = try? JSONEncoder().encode(games) {
            try? data.write(to: gamesFile, options: .atomic)
        }
    }

    private func loadAll() {
        if let data = try? Data(contentsOf: hostsFile),
           let loaded = try? JSONDecoder().decode([HostRecord].self, from: data) {
            hosts = loaded
        }
        if let data = try? Data(contentsOf: settingsFile),
           let loaded = try? JSONDecoder().decode(StreamSettings.self, from: data) {
            settings = loaded
        }
        if let data = try? Data(contentsOf: shortcutsFile),
           let loaded = try? JSONDecoder().decode([CustomShortcutKey].self, from: data) {
            shortcuts = loaded
        }
        if let data = try? Data(contentsOf: gamesFile),
           let loaded = try? JSONDecoder().decode([GameLauncherItem].self, from: data) {
            games = loaded
        }
    }
}
