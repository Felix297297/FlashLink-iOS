// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum WanRouteError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let msg): return msg
        }
    }
}

final class WanRouteClient {
    private let hostRecord: HostRecord
    private let store: HostStore
    private let sessionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let signalDir: URL
    private var closed = false

    private(set) var selectedRouteLabel = "跨網 P2P 直連"

    init(hostRecord: HostRecord, store: HostStore = .shared) {
        self.hostRecord = hostRecord
        self.store = store
        self.signalDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wan-\(sessionId)", isDirectory: true)
    }

    func open(onStage: @escaping @Sendable (String) -> Void) async throws -> (host: String, basePort: Int) {
        guard let profile = store.activeSignalProfile(for: hostRecord),
              let endpoint = profile.parsedEndpoint else {
            throw WanRouteError.failed("信令配置無效，請在進階設定中檢查或重設為官方信令。")
        }

        try? FileManager.default.removeItem(at: signalDir)
        try FileManager.default.createDirectory(at: signalDir, withIntermediateDirectories: true)

        await MainActor.run { onStage("查詢電腦跨網狀態…") }
        let locateJson = try await exchange(endpoint: endpoint, profile: profile, op: "locate", data: "")
        guard let locateObj = locateJson,
              let basePort = locateObj["base"] as? Int,
              (1032...65514).contains(basePort) else {
            throw WanRouteError.failed("無法取得電腦跨網埠號，請確認 Windows 端已開啟並連線。")
        }

        var usingTurn = false
        if hostRecord.turn.enabled,
           !hostRecord.turn.host.isEmpty,
           let relaySupported = locateObj["relaySupported"] as? Bool, relaySupported,
           let clientTurnSupported = locateObj["clientTurnSupported"] as? Bool, clientTurnSupported {
            usingTurn = true
            let turnPayload: [String: Any] = [
                "host": hostRecord.turn.host,
                "port": hostRecord.turn.port,
                "username": hostRecord.turn.username,
                "password": hostRecord.turn.password,
                "relayOnly": hostRecord.turn.relayOnly
            ]
            let turnData = try JSONSerialization.data(withJSONObject: turnPayload)
            try turnData.write(to: signalDir.appendingPathComponent("turn.json"), options: .atomic)
        } else if hostRecord.turn.enabled && hostRecord.turn.relayOnly {
            throw WanRouteError.failed("已設為強制使用自建 TURN 中繼，但遠端主機或信令不支援。")
        }

        await MainActor.run { onStage("收集本機 ICE 連線候選位址…") }
        let startRc = fl_wan_bridge_start(signalDir.path, Int32(basePort), profile.stun, profile.stunAlternate ?? "", nil, nil)
        guard startRc == 0 else {
            throw WanRouteError.failed("無法啟動本地跨網 P2P 橋接引擎。")
        }

        let localSdpUrl = signalDir.appendingPathComponent("local.sdp")
        var offerSdp = try await waitForFile(url: localSdpUrl, timeoutSec: 35)
        if usingTurn {
            if !offerSdp.hasSuffix("\n") { offerSdp += "\r\n" }
            offerSdp += "a=x-flashlink-relay:1\r\na=x-flashlink-client-turn:1\r\n"
        }

        await MainActor.run { onStage("傳送加密連線邀請至信令伺服器…") }
        _ = try await exchange(endpoint: endpoint, profile: profile, op: "offer", data: offerSdp)

        await MainActor.run { onStage("等待電腦回應並驗證配對簽名…") }
        let deadline = Date().addingTimeInterval(60)
        var answerObj: [String: Any]?
        while Date() < deadline {
            if closed { throw WanRouteError.failed("連線已取消") }
            if let obj = try await exchange(endpoint: endpoint, profile: profile, op: "read", data: "") {
                answerObj = obj
                break
            }
            try await Task.sleep(nanoseconds: 1_150_000_000)
        }
        guard let answerObj else {
            throw WanRouteError.failed("等待電腦跨網應答逾時。")
        }

        let answerSdp = try verifyAnswer(answerObj)
        let pendingUrl = signalDir.appendingPathComponent("answer.tmp")
        let remoteUrl = signalDir.appendingPathComponent("remote.sdp")
        try answerSdp.data(using: .utf8)?.write(to: pendingUrl, options: .atomic)
        try FileManager.default.moveItem(at: pendingUrl, to: remoteUrl)

        await MainActor.run { onStage("正在打洞建立加密串流通道…") }
        let readyUrl = signalDir.appendingPathComponent("ready")
        let readyText = try await waitForFile(url: readyUrl, timeoutSec: 90)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard readyText == "127.0.0.1:\(basePort)" else {
            throw WanRouteError.failed("跨網通道啟動異常（\(readyText)）")
        }

        let routeUrl = signalDir.appendingPathComponent("route")
        let routeCode = (try? String(contentsOf: routeUrl, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "direct"
        switch routeCode {
        case "relay": selectedRouteLabel = "自建 TURN 中繼"
        case "ipv6": selectedRouteLabel = "跨網 IPv6 直連"
        case "ipv4": selectedRouteLabel = "跨網 IPv4 直連"
        default: selectedRouteLabel = "跨網 P2P 直連"
        }

        return ("127.0.0.1", basePort)
    }

    func close() {
        closed = true
        fl_wan_bridge_stop()
        try? FileManager.default.removeItem(at: signalDir)
    }

    private func waitForFile(url: URL, timeoutSec: TimeInterval) async throws -> String {
        let deadline = Date().addingTimeInterval(timeoutSec)
        while Date() < deadline {
            if closed { throw WanRouteError.failed("連線已取消") }
            if fl_wan_bridge_is_running() == 0 && !FileManager.default.fileExists(atPath: url.path) {
                let err = fl_wan_bridge_last_error().map { String(cString: $0) } ?? ""
                let hint = err.isEmpty ? "" : "（\(err)）"
                throw WanRouteError.failed("跨網 P2P 連線失敗\(hint)。5G 行動網路常為對稱型 NAT 無法直接打洞，建議改用 Tailscale、Cloudflare WSS 隧道，或設定個人 TURN 中繼。")
            }
            if FileManager.default.fileExists(atPath: url.path),
               let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
                return text
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw WanRouteError.failed("跨網連線階段逾時（\(url.lastPathComponent)）")
    }

    private func signedMessage(op: String, time: Int64, data: String) -> Data {
        let dataBytes = Array(data.utf8)
        var hash = [UInt8](repeating: 0, count: 32)
        dataBytes.withUnsafeBufferPointer { ptr in
            fl_sha256(ptr.baseAddress, dataBytes.count, &hash)
        }
        let hexHash = hash.map { String(format: "%02x", $0) }.joined()
        let msg = "FlashLink-WAN/2\n\(op)\n\(hostRecord.id)\n\(store.clientFingerprint)\n\(sessionId)\n\(time)\n\(hexHash)"
        return Data(msg.utf8)
    }

    private func exchange(endpoint: (host: String, port: Int, pathPrefix: String),
                          profile: SignalProfile,
                          op: String,
                          data: String) async throws -> [String: Any]? {
        let now = Int64(Date().timeIntervalSince1970)
        let toSign = signedMessage(op: op, time: now, data: data)
        var sigBuf = [UInt8](repeating: 0, count: 512)
        var sigLen = 0
        let rc = toSign.withUnsafeBytes { raw in
            fl_crypto_rsa_sign_sha256(store.clientKeyPem,
                                       raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                       toSign.count,
                                       &sigBuf,
                                       sigBuf.count,
                                       &sigLen)
        }
        guard rc == 0 else { throw WanRouteError.failed("無法簽署跨網請求") }

        let certDer = try Self.pemToDer(store.clientCertPem)
        let bodyObj: [String: Any] = [
            "op": op,
            "host": hostRecord.id,
            "client": store.clientFingerprint,
            "session": sessionId,
            "time": now,
            "data": data,
            "cert": certDer.base64EncodedString(),
            "sig": Data(sigBuf[0..<sigLen]).base64EncodedString()
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
        let bodyStr = String(data: bodyData, encoding: .utf8) ?? "{}"
        let path = (endpoint.pathPrefix.isEmpty || endpoint.pathPrefix == "/") ? "/v2/exchange" : "\(endpoint.pathPrefix)/v2/exchange"
        let httpReq = "POST \(path) HTTP/1.1\r\nHost: \(endpoint.host):\(endpoint.port)\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n\(bodyStr)"

        return try await Task.detached(priority: .userInitiated) {
            let reqBytes = Array(httpReq.utf8)
            var outBuf = [UInt8](repeating: 0, count: 128 * 1024)
            var outLen = 0
            let tlsRc = reqBytes.withUnsafeBufferPointer { ptr in
                fl_tls_exchange(endpoint.host,
                                Int32(endpoint.port),
                                5500,
                                profile.certSha256.lowercased(),
                                nil,
                                nil,
                                nil,
                                ptr.baseAddress,
                                reqBytes.count,
                                0,
                                &outBuf,
                                outBuf.count,
                                &outLen,
                                nil,
                                0)
            }
            guard tlsRc == 0, outLen > 0 else {
                throw WanRouteError.failed("無法連線至信令伺服器 \(endpoint.host):\(endpoint.port)")
            }
            let raw = Data(outBuf[0..<outLen])
            let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
            guard let range = raw.range(of: sep) else {
                throw WanRouteError.failed("信令伺服器回應格式錯誤")
            }
            let header = String(data: raw[..<range.lowerBound], encoding: .utf8) ?? ""
            let firstLine = header.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let statusCode = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0

            if statusCode == 204 { return nil }
            if statusCode == 404 {
                throw WanRouteError.failed("信令伺服器找不到這台已配對電腦，請確認 Windows 端在線且已選用相同信令伺服器。")
            }
            if statusCode == 401 {
                throw WanRouteError.failed("跨網請求驗證失敗，請確認兩端系統時間與配對狀態。")
            }
            guard statusCode == 200 else {
                throw WanRouteError.failed("信令伺服器回傳錯誤碼 \(statusCode)")
            }

            let respBodyStr = try MoonlightHttpClient.decodeHttpResponse(raw)
            guard let jsonData = respBodyStr.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                throw WanRouteError.failed("無法解析信令回應 JSON")
            }
            return obj
        }.value
    }

    private func verifyAnswer(_ obj: [String: Any]) throws -> String {
        guard let op = obj["op"] as? String, op == "answer",
              let h = obj["host"] as? String, h == hostRecord.id,
              let c = obj["client"] as? String, c == store.clientFingerprint,
              let s = obj["session"] as? String, s == sessionId,
              let time = obj["time"] as? Int64,
              let sdp = obj["data"] as? String, !sdp.isEmpty,
              let certB64 = obj["cert"] as? String,
              let sigB64 = obj["sig"] as? String,
              let certData = Data(base64Encoded: certB64),
              let sigData = Data(base64Encoded: sigB64) else {
            throw WanRouteError.failed("電腦跨網應答欄位格式錯誤。")
        }

        let now = Int64(Date().timeIntervalSince1970)
        guard abs(now - time) <= 90 else {
            throw WanRouteError.failed("電腦應答時間戳偏差過大，請檢查兩端系統時間。")
        }

        let expectedDer = try Self.pemToDer(hostRecord.serverCertPem)
        guard certData == expectedDer else {
            throw WanRouteError.failed("電腦跨網應答憑證與配對主機不符。")
        }

        let msg = signedMessage(op: "answer", time: time, data: sdp)
        let ok = msg.withUnsafeBytes { msgPtr in
            sigData.withUnsafeBytes { sigPtr in
                fl_crypto_rsa_verify_sha256(hostRecord.serverCertPem,
                                            msgPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                            msg.count,
                                            sigPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                            sigData.count)
            }
        }
        guard ok == 0 else {
            throw WanRouteError.failed("電腦跨網應答簽章驗證失敗。")
        }
        return sdp
    }

    private static func pemToDer(_ pem: String) throws -> Data {
        var der = [UInt8](repeating: 0, count: 8192)
        var len = 0
        guard fl_crypto_cert_pem_to_der(pem, &der, der.count, &len) == 0 else {
            throw WanRouteError.failed("無法轉換憑證為 DER 格式")
        }
        return Data(der[0..<len])
    }
}
