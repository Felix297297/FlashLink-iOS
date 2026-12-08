// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct ServerInfo {
    var hostName: String = ""
    var uuid: String = ""
    var appVersion: String = "7.1.431.-1"
    var gfeVersion: String = ""
    var pairStatus: Int = 0
    var currentGame: Int = 0
    var codecSupport: Int = 0
}

struct NvAppItem {
    var id: Int
    var title: String
}

enum MoonlightHttpError: LocalizedError {
    case network(String)
    case httpStatus(Int, String)
    case missingApp(String)

    var errorDescription: String? {
        switch self {
        case .network(let msg): return msg
        case .httpStatus(let code, let msg): return "HTTP \(code): \(msg)"
        case .missingApp(let msg): return msg
        }
    }
}

final class MoonlightHttpClient {
    let host: String
    let httpPort: Int
    let httpsPort: Int
    let uniqueId: String
    let serverCertSha256: String
    let clientCertPem: String
    let clientKeyPem: String

    init(host: String,
         basePort: Int,
         uniqueId: String,
         serverCertSha256: String,
         clientCertPem: String,
         clientKeyPem: String) {
        self.host = host
        self.httpPort = basePort
        self.httpsPort = basePort - 5
        self.uniqueId = uniqueId
        self.serverCertSha256 = serverCertSha256
        self.clientCertPem = clientCertPem
        self.clientKeyPem = clientKeyPem
    }

    func getHttpServerInfo() async throws -> (xml: String, info: ServerInfo) {
        let xml = try await httpGet(path: "/serverinfo?uniqueid=\(uniqueId)&uuid=\(UUID().uuidString)")
        return (xml, parseServerInfo(xml))
    }

    func httpGet(path: String, timeoutSec: TimeInterval = 5) async throws -> String {
        guard let url = URL(string: "http://\(host):\(httpPort)\(path)") else {
            throw MoonlightHttpError.network("無效的主機網址")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSec)
        req.httpMethod = "GET"
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let httpResp = resp as? HTTPURLResponse, httpResp.statusCode != 200 {
            throw MoonlightHttpError.httpStatus(httpResp.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func httpsGet(path: String, timeoutMs: Int = 5000) async throws -> String {
        try await Task.detached(priority: .userInitiated) { [self] in
            let requestStr = "GET \(path) HTTP/1.1\r\nHost: \(host):\(httpsPort)\r\nConnection: close\r\n\r\n"
            let reqBytes = Array(requestStr.utf8)
            var outBuf = [UInt8](repeating: 0, count: 256 * 1024)
            var outLen: Int = 0
            let rc = reqBytes.withUnsafeBufferPointer { reqPtr in
                fl_tls_exchange(host,
                                Int32(httpsPort),
                                Int32(timeoutMs),
                                serverCertSha256,
                                nil,
                                clientCertPem,
                                clientKeyPem,
                                reqPtr.baseAddress,
                                reqBytes.count,
                                0,
                                &outBuf,
                                outBuf.count,
                                &outLen,
                                nil,
                                0)
            }
            guard rc == 0, outLen > 0 else {
                throw MoonlightHttpError.network("無法建立加密 HTTPS 連線（\(host):\(httpsPort)）")
            }
            let rawData = Data(outBuf[0..<outLen])
            return try Self.decodeHttpResponse(rawData)
        }.value
    }

    func getAuthenticatedServerInfo() async throws -> ServerInfo {
        let xml = try await httpsGet(path: "/serverinfo?uniqueid=\(uniqueId)&uuid=\(UUID().uuidString)")
        return parseServerInfo(xml)
    }

    func getAppList() async throws -> [NvAppItem] {
        let xml = try await httpsGet(path: "/applist?uniqueid=\(uniqueId)&uuid=\(UUID().uuidString)")
        return parseAppList(xml)
    }

    func launchOrResumeDesktop(appId: Int,
                               isRunningSameApp: Bool,
                               width: Int,
                               height: Int,
                               fps: Int,
                               localAudioPlayMode: Int,
                               riKeyHex: String,
                               riKeyId: UInt32) async throws -> String {
        let action = isRunningSameApp ? "resume" : "launch"
        let surround = 196610 // Stereo 2.0 channel mask
        var path = "/\(action)?uniqueid=\(uniqueId)&uuid=\(UUID().uuidString)"
        path += "&appid=\(appId)"
        path += "&mode=\(width)x\(height)x\(fps)"
        path += "&additionalStates=1&sops=1"
        path += "&rikey=\(riKeyHex)&rikeyid=\(riKeyId)"
        if action == "launch" {
            path += "&localAudioPlayMode=\(localAudioPlayMode)"
            path += "&surroundAudioInfo=\(surround)"
            path += "&corever=1"
        }
        let xml = try await httpsGet(path: path, timeoutMs: 12000)
        if let sessionUrl = Self.xmlTag("sessionUrl0", in: xml), !sessionUrl.isEmpty {
            return sessionUrl
        }
        let statusMsg = Self.xmlAttribute("status_message", in: xml) ?? "啟動串流失敗"
        throw MoonlightHttpError.network(statusMsg)
    }

    func cancelApp() async throws {
        _ = try await httpsGet(path: "/cancel?uniqueid=\(uniqueId)&uuid=\(UUID().uuidString)")
    }

    // MARK: - XML Helpers

    func parseServerInfo(_ xml: String) -> ServerInfo {
        var info = ServerInfo()
        info.hostName = Self.xmlTag("hostname", in: xml) ?? ""
        info.uuid = Self.xmlTag("uniqueid", in: xml) ?? ""
        info.appVersion = Self.xmlTag("appversion", in: xml) ?? "7.1.431.-1"
        info.gfeVersion = Self.xmlTag("GfeVersion", in: xml) ?? ""
        info.pairStatus = Int(Self.xmlTag("PairStatus", in: xml) ?? "0") ?? 0
        info.currentGame = Int(Self.xmlTag("currentgame", in: xml) ?? "0") ?? 0
        info.codecSupport = Int(Self.xmlTag("ServerCodecModeSupport", in: xml) ?? "0") ?? 0
        return info
    }

    func parseAppList(_ xml: String) -> [NvAppItem] {
        var items: [NvAppItem] = []
        var searchRange = xml.startIndex..<xml.endIndex
        while let appStart = xml.range(of: "<App>", range: searchRange),
              let appEnd = xml.range(of: "</App>", range: appStart.upperBound..<xml.endIndex) {
            let block = String(xml[appStart.upperBound..<appEnd.lowerBound])
            if let idStr = Self.xmlTag("ID", in: block),
               let id = Int(idStr),
               let title = Self.xmlTag("AppTitle", in: block) {
                items.append(NvAppItem(id: id, title: title))
            }
            searchRange = appEnd.upperBound..<xml.endIndex
        }
        return items
    }

    static func xmlTag(_ tag: String, in xml: String) -> String? {
        let open = "<\(tag)>"
        let close = "</\(tag)>"
        guard let r1 = xml.range(of: open),
              let r2 = xml.range(of: close, range: r1.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[r1.upperBound..<r2.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func xmlAttribute(_ attr: String, in xml: String) -> String? {
        let key = "\(attr)=\""
        guard let r1 = xml.range(of: key),
              let r2 = xml.range(of: "\"", range: r1.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[r1.upperBound..<r2.lowerBound])
    }

    static func decodeHttpResponse(_ raw: Data) throws -> String {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = raw.range(of: sep) else {
            return String(data: raw, encoding: .utf8) ?? ""
        }
        let headerText = String(data: raw[..<range.lowerBound], encoding: .utf8) ?? ""
        let bodyData = raw[range.upperBound...]

        if let firstLine = headerText.components(separatedBy: "\r\n").first {
            let parts = firstLine.split(separator: " ")
            if parts.count >= 2, let code = Int(parts[1]), code >= 400 {
                let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""
                throw MoonlightHttpError.httpStatus(code, bodyStr)
            }
        }

        if headerText.lowercased().contains("transfer-encoding: chunked") {
            let decoded = decodeChunked(Data(bodyData))
            return String(data: decoded, encoding: .utf8) ?? ""
        }
        return String(data: bodyData, encoding: .utf8) ?? ""
    }

    private static func decodeChunked(_ data: Data) -> Data {
        var result = Data()
        var idx = data.startIndex
        let crlf = Data([0x0D, 0x0A])
        while idx < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.endIndex) else { break }
            let sizeStr = (String(data: data[idx..<lineEnd.lowerBound], encoding: .ascii) ?? "")
                .split(separator: ";").first.map(String.init) ?? ""
            guard let chunkSize = Int(sizeStr.trimmingCharacters(in: .whitespaces), radix: 16), chunkSize > 0 else {
                break
            }
            let payloadStart = lineEnd.upperBound
            let payloadEnd = min(data.endIndex, payloadStart + chunkSize)
            result.append(data[payloadStart..<payloadEnd])
            idx = min(data.endIndex, payloadEnd + 2)
        }
        return result
    }
}
