// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum PairingError: LocalizedError {
    case rejected(String)
    case crypto(String)

    var errorDescription: String? {
        switch self {
        case .rejected(let msg): return msg
        case .crypto(let msg): return msg
        }
    }
}

final class FlashLinkPairingClient {
    let host: String
    let basePort: Int
    let targetCertSha256: String
    let store: HostStore

    let token: String
    let pin: String
    let verificationCode: String

    init(host: String, basePort: Int, targetCertSha256: String, store: HostStore = .shared) {
        self.host = host
        self.basePort = basePort
        self.targetCertSha256 = targetCertSha256.lowercased()
        self.store = store

        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        self.token = bytes.map { String(format: "%02x", $0) }.joined()
        self.pin = String(format: "%04d", Int.random(in: 0..<10000))

        let prefix = String(self.targetCertSha256.prefix(12)).uppercased()
        let p1 = prefix.prefix(4)
        let p2 = prefix.dropFirst(4).prefix(4)
        let p3 = prefix.dropFirst(8).prefix(4)
        self.verificationCode = "\(p1) \(p2) \(p3) \(self.pin)"
    }

    func pair(onVerificationCode: @escaping @Sendable (String) -> Void) async throws -> (serverCertPem: String, uuid: String) {
        // 1. Send FLASHLINK_PAIR/1 consent request over pinned TLS (basePort - 8)
        let leafPem = try await queueConsent()
        await MainActor.run {
            onVerificationCode(self.verificationCode)
        }

        // 2. Run Moonlight /pair cryptographic challenge with devicename=FlashLink-<token>
        let http = MoonlightHttpClient(
            host: host,
            basePort: basePort,
            uniqueId: store.uniqueId,
            serverCertSha256: targetCertSha256,
            clientCertPem: store.clientCertPem,
            clientKeyPem: store.clientKeyPem
        )
        _ = try await http.getHttpServerInfo()

        let deviceName = "FlashLink-\(token)"
        var saltBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &saltBytes)
        let saltHex = Self.hex(saltBytes)
        let clientCertHex = Self.hex(Array(store.clientCertPem.utf8))

        let certResp = try await http.httpGet(
            path: "/pair?uniqueid=\(store.uniqueId)&devicename=\(deviceName)&updateState=1&phrase=getservercert&salt=\(saltHex)&clientcert=\(clientCertHex)",
            timeoutSec: 90
        )
        guard MoonlightHttpClient.xmlTag("paired", in: certResp) == "1",
              let plainCertHex = MoonlightHttpClient.xmlTag("plaincert", in: certResp),
              let plainCertBytes = Self.unhex(plainCertHex),
              let serverCertPem = String(bytes: plainCertBytes, encoding: .utf8) else {
            throw PairingError.rejected("電腦未授權此連線，或確認碼已失效。")
        }

        // Pin check against discovered host fingerprint
        var fpBuf = [CChar](repeating: 0, count: 65)
        guard fl_crypto_cert_sha256_pem(serverCertPem, &fpBuf) == 0,
              String(cString: fpBuf).lowercased() == targetCertSha256 else {
            throw PairingError.rejected("主機憑證指紋不一致，配對已中止。")
        }

        // Derive AES-128 key from salt + PIN
        var aesKey = [UInt8](repeating: 0, count: 16)
        fl_moonlight_derive_aes_key(saltBytes, pin, &aesKey)

        // Step 3: Send random clientchallenge encrypted with aesKey
        var randomChallenge = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &randomChallenge)
        var encChallenge = [UInt8](repeating: 0, count: 16)
        guard fl_aes_ecb_encrypt(aesKey, randomChallenge, &encChallenge, 16) == 0 else {
            throw PairingError.crypto("AES 加密失敗")
        }

        let challengeRespXml = try await http.httpGet(
            path: "/pair?uniqueid=\(store.uniqueId)&devicename=\(deviceName)&updateState=1&clientchallenge=\(Self.hex(encChallenge))",
            timeoutSec: 15
        )
        guard MoonlightHttpClient.xmlTag("paired", in: challengeRespXml) == "1",
              let encServerRespHex = MoonlightHttpClient.xmlTag("challengeresponse", in: challengeRespXml),
              let encServerResp = Self.unhex(encServerRespHex),
              encServerResp.count >= 48 else {
            throw PairingError.rejected("主機拒絕配對挑戰回應。")
        }

        var decServerResp = [UInt8](repeating: 0, count: encServerResp.count)
        guard fl_aes_ecb_decrypt(aesKey, encServerResp, &decServerResp, encServerResp.count) == 0 else {
            throw PairingError.crypto("解密伺服器回應失敗")
        }

        let serverResponseHash = Array(decServerResp[0..<32])
        let serverChallenge = Array(decServerResp[32..<48])

        // Step 4: Send serverchallengeresp
        var clientSecret = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &clientSecret)

        let clientCertSig = try Self.certSignature(pem: store.clientCertPem)
        var respInput = Data(serverChallenge)
        respInput.append(contentsOf: clientCertSig)
        respInput.append(contentsOf: clientSecret)

        var clientChallengeHash = [UInt8](repeating: 0, count: 32)
        respInput.withUnsafeBytes { ptr in
            fl_sha256(ptr.baseAddress?.assumingMemoryBound(to: UInt8.self), respInput.count, &clientChallengeHash)
        }
        var encClientChallengeHash = [UInt8](repeating: 0, count: 32)
        guard fl_aes_ecb_encrypt(aesKey, clientChallengeHash, &encClientChallengeHash, 32) == 0 else {
            throw PairingError.crypto("加密客戶端回應失敗")
        }

        let pairingSecretXml = try await http.httpGet(
            path: "/pair?uniqueid=\(store.uniqueId)&devicename=\(deviceName)&updateState=1&serverchallengeresp=\(Self.hex(encClientChallengeHash))",
            timeoutSec: 15
        )
        guard MoonlightHttpClient.xmlTag("paired", in: pairingSecretXml) == "1",
              let serverSecretHex = MoonlightHttpClient.xmlTag("pairingsecret", in: pairingSecretXml),
              let serverSecretAll = Self.unhex(serverSecretHex),
              serverSecretAll.count > 16 else {
            throw PairingError.rejected("主機未回傳配對密鑰。")
        }

        let serverSecret = Array(serverSecretAll[0..<16])
        let serverSig = Array(serverSecretAll[16...])

        let serverCertSig = try Self.certSignature(pem: serverCertPem)
        var expectedInput = Data(randomChallenge)
        expectedInput.append(contentsOf: serverCertSig)
        expectedInput.append(contentsOf: serverSecret)
        var expectedHash = [UInt8](repeating: 0, count: 32)
        expectedInput.withUnsafeBytes { ptr in
            fl_sha256(ptr.baseAddress?.assumingMemoryBound(to: UInt8.self), expectedInput.count, &expectedHash)
        }
        guard expectedHash == serverResponseHash else {
            throw PairingError.rejected("PIN 確認碼核對失敗。")
        }

        let verifyRc = serverSecret.withUnsafeBufferPointer { sPtr in
            serverSig.withUnsafeBufferPointer { sigPtr in
                fl_crypto_rsa_verify_sha256(serverCertPem, sPtr.baseAddress, serverSecret.count, sigPtr.baseAddress, serverSig.count)
            }
        }
        guard verifyRc == 0 else {
            throw PairingError.rejected("主機簽名驗證失敗。")
        }

        // Step 5: Sign clientSecret and send clientpairingsecret
        var sigBuf = [UInt8](repeating: 0, count: 512)
        var sigLen = 0
        let signRc = clientSecret.withUnsafeBufferPointer { sPtr in
            fl_crypto_rsa_sign_sha256(store.clientKeyPem, sPtr.baseAddress, clientSecret.count, &sigBuf, sigBuf.count, &sigLen)
        }
        guard signRc == 0 else {
            throw PairingError.crypto("簽署客戶端配對密鑰失敗")
        }
        var clientPairingSecret = Data(clientSecret)
        clientPairingSecret.append(contentsOf: sigBuf[0..<sigLen])

        let finalXml = try await http.httpGet(
            path: "/pair?uniqueid=\(store.uniqueId)&devicename=\(deviceName)&updateState=1&clientpairingsecret=\(Self.hex(Array(clientPairingSecret)))",
            timeoutSec: 15
        )
        guard MoonlightHttpClient.xmlTag("paired", in: finalXml) == "1" else {
            throw PairingError.rejected("主機最終確認失敗。")
        }

        // Step 6: pairchallenge over mTLS
        let challengeHttps = try await http.httpsGet(
            path: "/pair?uniqueid=\(store.uniqueId)&devicename=\(deviceName)&updateState=1&phrase=pairchallenge"
        )
        guard MoonlightHttpClient.xmlTag("paired", in: challengeHttps) == "1" else {
            throw PairingError.rejected("HTTPS 配對驗證失敗。")
        }

        let authedInfo = try await http.getAuthenticatedServerInfo()
        guard authedInfo.pairStatus == 1 else {
            throw PairingError.rejected("電腦未確認配對。")
        }
        return (leafPem, authedInfo.uuid)
    }

    private func queueConsent() async throws -> String {
        try await Task.detached(priority: .userInitiated) { [self] in
            let msg = "FLASHLINK_PAIR/1 \(token) \(pin) \(HostStore.deviceDisplayName)\n"
            let msgBytes = Array(msg.utf8)
            var replyBuf = [UInt8](repeating: 0, count: 256)
            var replyLen = 0
            var peerPemBuf = [CChar](repeating: 0, count: 8192)
            let rc = msgBytes.withUnsafeBufferPointer { ptr in
                fl_tls_exchange(host,
                                Int32(basePort - 8),
                                5000,
                                targetCertSha256,
                                nil,
                                nil,
                                nil,
                                ptr.baseAddress,
                                msgBytes.count,
                                1,
                                &replyBuf,
                                replyBuf.count,
                                &replyLen,
                                &peerPemBuf,
                                peerPemBuf.count)
            }
            guard rc == 0,
                  let reply = String(bytes: replyBuf[0..<replyLen], encoding: .utf8),
                  reply == "OK\n" else {
                let rawReply = String(bytes: replyBuf[0..<replyLen], encoding: .utf8) ?? ""
                throw PairingError.rejected("電腦未接受配對請求（碼 \(rc) \(rawReply.trimmingCharacters(in: .whitespacesAndNewlines))），請確認兩端位於同一區域網路並稍後重試。")
            }
            return String(cString: peerPemBuf)
        }.value
    }

    private static func certSignature(pem: String) throws -> [UInt8] {
        var sig = [UInt8](repeating: 0, count: 1024)
        var len = 0
        guard fl_crypto_cert_signature(pem, &sig, sig.count, &len) == 0 else {
            throw PairingError.crypto("無法讀取憑證簽章")
        }
        return Array(sig[0..<len])
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func unhex(_ hex: String) -> [UInt8]? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }
}
