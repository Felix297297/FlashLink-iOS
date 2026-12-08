// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Foundation

final class FlashLinkControlLease: @unchecked Sendable {
    private let host: String
    private let basePort: Int
    private let serverCertSha256: String
    private let store: HostStore

    private let queue = DispatchQueue(label: "dev.flashlink.control.lease")
    private var timer: DispatchSourceTimer?
    private var sessionId: Int64 = 0
    private var sequence: Int64 = 0
    private var phase: String = "live"
    private var closed = false
    private var routeMode: AudioRouteMode
    private var afterPolicy: AudioAfterDisconnect
    private var managed: Bool = false

    init(host: String,
         basePort: Int,
         serverCertSha256: String,
         routeMode: AudioRouteMode,
         afterPolicy: AudioAfterDisconnect,
         store: HostStore = .shared) {
        self.host = host
        self.basePort = basePort
        self.serverCertSha256 = serverCertSha256
        self.routeMode = routeMode
        self.afterPolicy = afterPolicy
        self.store = store
    }

    func queryAudioCapability() async -> Int {
        let caps2 = await sendCommand("FLASHLINK_AUDIO_CAPS/2")
        if caps2 == "OK" { return 2 }
        let caps1 = await sendCommand("FLASHLINK_AUDIO_CAPS/1")
        return caps1 == "OK" ? 1 : 0
    }

    func startHeartbeat(managedAudio: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.managed = managedAudio
            self.closed = false
            self.sessionId = Int64(Date().timeIntervalSince1970 * 1000)
            self.sequence = 0
            self.phase = managedAudio && self.routeMode == .controller ? "prepare" : "live"

            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(1800))
            t.setEventHandler { [weak self] in
                self?.sendBeat()
            }
            self.timer?.cancel()
            self.timer = t
            t.resume()
        }
    }

    func markLive() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            if self.phase == "prepare" {
                self.phase = "live"
            }
            self.sendBeat()
        }
    }

    func updateAudio(route: AudioRouteMode, after: AudioAfterDisconnect) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.routeMode = route
            self.afterPolicy = after
            self.sendBeat()
        }
    }

    func stop(ended: Bool) {
        queue.sync {
            guard !closed else { return }
            closed = true
            timer?.cancel()
            timer = nil
            if managed {
                phase = ended ? "end" : "cancel"
                sendBeatSync()
            }
        }
    }

    func queryPrivacy() async -> (PrivacyState, String) {
        let reply = await sendCommand("FLASHLINK_PRIVACY/1 query")
        return Self.parsePrivacyReply(reply)
    }

    func setPrivacy(enabled: Bool) async -> (PrivacyState, String) {
        let reply = await sendCommand("FLASHLINK_PRIVACY/1 \(enabled ? "on" : "off")")
        return Self.parsePrivacyReply(reply)
    }

    func leavePrivacy(lockScreen: Bool) async {
        _ = await sendCommand("FLASHLINK_PRIVACY/1 \(lockScreen ? "leave_lock" : "leave_restore")")
    }

    func listDisplays() async -> (status: String, displays: [DisplayInfo]) {
        let reply = await sendCommand("FLASHLINK_DISPLAYS/1 list", timeoutMs: 5500)
        return Self.parseDisplaysReply(reply)
    }

    func selectDisplay(id: String) async -> (status: String, displays: [DisplayInfo]) {
        let reply = await sendCommand("FLASHLINK_DISPLAYS/1 select \(id)", timeoutMs: 5500)
        return Self.parseDisplaysReply(reply)
    }

    private func sendBeat() {
        guard !closed else { return }
        sendBeatSync()
        if phase == "prepare" {
            phase = "live"
        }
    }

    private func sendBeatSync() {
        let msg: String
        if managed {
            sequence += 1
            let vol = Int((AVAudioSession.sharedInstance().outputVolume * 100).rounded())
            let clamped = max(0, min(100, vol))
            let muted = clamped == 0 ? 1 : 0
            let routeStr = (phase == "prepare" || phase == "cancel") ? "controller" : routeMode.rawValue
            msg = "FLASHLINK_STREAM/2 \(sessionId) \(sequence) \(phase) \(routeStr) \(afterPolicy.rawValue) \(clamped) \(muted)"
        } else {
            msg = "FLASHLINK_STREAM/1"
        }
        _ = exchangeBlocking(message: msg, timeoutMs: 1800)
    }

    private func sendCommand(_ command: String, timeoutMs: Int = 2500) async -> String? {
        await Task.detached(priority: .userInitiated) { [self] in
            exchangeBlocking(message: command, timeoutMs: timeoutMs)
        }.value
    }

    private func exchangeBlocking(message: String, timeoutMs: Int) -> String? {
        let payload = Array((message + "\n").utf8)
        var outBuf = [UInt8](repeating: 0, count: 8192)
        var outLen = 0
        let rc = payload.withUnsafeBufferPointer { ptr in
            fl_tls_exchange(host,
                            Int32(basePort - 8),
                            Int32(timeoutMs),
                            serverCertSha256,
                            nil,
                            store.clientCertPem,
                            store.clientKeyPem,
                            ptr.baseAddress,
                            payload.count,
                            0,
                            &outBuf,
                            outBuf.count,
                            &outLen,
                            nil,
                            0)
        }
        guard rc == 0, outLen > 0 else { return nil }
        return String(bytes: outBuf[0..<outLen], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parsePrivacyReply(_ raw: String?) -> (PrivacyState, String) {
        guard let raw else { return (.unavailable, "未能確認電腦的防窺狀態") }
        let line = raw.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch line {
        case "NO": return (.legacy, "請更新 Windows 端")
        case "PRIVACY/1 OFF": return (.off, "")
        case "PRIVACY/1 PREPARING": return (.preparing, "")
        case "PRIVACY/1 ON": return (.on, "")
        case "PRIVACY/1 LEAVING": return (.leaving, "")
        default:
            if line.hasPrefix("PRIVACY/1 UNAVAILABLE ") {
                return (.unavailable, String(line.dropFirst("PRIVACY/1 UNAVAILABLE ".count)))
            }
            return (.unavailable, line)
        }
    }

    private static func parseDisplaysReply(_ raw: String?) -> (String, [DisplayInfo]) {
        guard let raw else { return ("unavailable", []) }
        let lines = raw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let header = lines.first else { return ("unavailable", []) }
        if header == "NO" { return ("legacy", []) }
        if header == "DISPLAYS/1 PRIVATE" { return ("private", []) }
        if header == "DISPLAYS/1 UNAVAILABLE" { return ("unavailable", []) }

        let fields = header.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "DISPLAYS/1", fields[1] == "OK" else {
            return ("unavailable", [])
        }
        let currentId = fields[2] == "-" ? "" : String(fields[2])
        var list: [DisplayInfo] = []
        for entry in lines.dropFirst() {
            if let sp = entry.firstIndex(of: " ") {
                let id = String(entry[..<sp])
                let name = String(entry[entry.index(after: sp)...]).trimmingCharacters(in: .whitespaces)
                list.append(DisplayInfo(id: id, name: name, isCurrent: id == currentId))
            }
        }
        return ("ok", list)
    }
}
