// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

struct DiscoveredHost: Identifiable, Equatable {
    let id: String       // 64-char SHA-256 hex
    let name: String
    let address: String  // IPv4
    let basePort: Int
}

enum LanDiscovery {
    static let discoveryPort: UInt16 = 47980

    static func scan(targetAddress: String? = nil, timeoutMs: Int = 1500) async throws -> [DiscoveredHost] {
        try await Task.detached(priority: .userInitiated) {
            try scanBlocking(targetAddress: targetAddress, timeoutMs: timeoutMs)
        }.value
    }

    private static func scanBlocking(targetAddress: String?, timeoutMs: Int) throws -> [DiscoveredHost] {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let query = "FLASHLINK_DISCOVER/1 \(nonce)\n"
        guard let queryData = query.data(using: .ascii) else { return [] }

        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else {
            throw NSError(domain: "FlashLinkDiscovery", code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: "無法建立 UDP 探索 Socket"])
        }
        defer { close(sock) }

        var broadcastEnable: Int32 = targetAddress == nil ? 1 : 0
        setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &broadcastEnable, socklen_t(MemoryLayout<Int32>.size))

        var destinations: [in_addr] = []
        if let target = targetAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
            if let resolved = resolveIPv4(target) {
                destinations.append(resolved)
            } else {
                throw NSError(domain: "FlashLinkDiscovery", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "無法解析目標 IPv4 位址：\(target)"])
            }
        } else {
            destinations = interfaceBroadcastAddresses()
            var global = in_addr()
            inet_pton(AF_INET, "255.255.255.255", &global)
            if !destinations.contains(where: { $0.s_addr == global.s_addr }) {
                destinations.append(global)
            }
        }

        var sentAny = false
        for dest in destinations {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = discoveryPort.bigEndian
            addr.sin_addr = dest

            let sent = queryData.withUnsafeBytes { rawBuf in
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(sock, rawBuf.baseAddress, queryData.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if sent > 0 { sentAny = true }
        }
        if !sentAny {
            throw NSError(domain: "FlashLinkDiscovery", code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: "無法發送區網探索封包，請檢查 iPhone 區域網路權限"])
        }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        var results: [String: DiscoveredHost] = [:]
        var buffer = [UInt8](repeating: 0, count: 512)

        while results.count < 64 {
            let remainingMs = Int(deadline.timeIntervalSinceNow * 1000)
            if remainingMs <= 0 { break }

            var fds = fd_set()
            fdZero(&fds)
            fdSet(sock, set: &fds)
            var tv = timeval(tv_sec: remainingMs / 1000, tv_usec: __darwin_suseconds_t((remainingMs % 1000) * 1000))
            let sel = select(sock + 1, &fds, nil, nil, &tv)
            if sel <= 0 { break }

            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(sock, &buffer, buffer.count, 0, sa, &senderLen)
                }
            }
            if n <= 0 || n >= buffer.count { continue }
            if UInt16(bigEndian: sender.sin_port) != discoveryPort { continue }

            guard let line = String(bytes: buffer[0..<n], encoding: .utf8), line.hasSuffix("\n") else { continue }
            let trimmed = String(line.dropLast())
            let parts = trimmed.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
            guard parts.count == 5,
                  parts[0] == "FLASHLINK_HOST/1",
                  parts[1] == nonce,
                  let port = Int(parts[2]),
                  (1032...65514).contains(port) else { continue }

            let certId = String(parts[3])
            guard certId.count == 64, certId.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                continue
            }
            let hostName = String(parts[4]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hostName.isEmpty, hostName.count <= 100 else { continue }

            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = sender.sin_addr
            inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN))
            let ipStr = String(cString: ipBuf)

            if results[certId] == nil {
                results[certId] = DiscoveredHost(id: certId, name: hostName, address: ipStr, basePort: port)
            }
            if targetAddress != nil { break }
        }

        return Array(results.values)
    }

    private static func resolveIPv4(_ host: String) -> in_addr? {
        var addr = in_addr()
        if inet_pton(AF_INET, host, &addr) == 1 {
            return addr
        }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        if let sa = first.pointee.ai_addr {
            return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        }
        return nil
    }

    private static func interfaceBroadcastAddresses() -> [in_addr] {
        var list: [in_addr] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return list }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let hasBroadcast = (flags & IFF_BROADCAST) != 0
            if isUp && !isLoopback && hasBroadcast,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               let dst = current.pointee.ifa_dstaddr,
               dst.pointee.sa_family == UInt8(AF_INET) {
                let bcast = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                if !list.contains(where: { $0.s_addr == bcast.s_addr }) {
                    list.append(bcast)
                }
            }
            ptr = current.pointee.ifa_next
        }
        return list
    }

    private static func fdZero(_ set: inout fd_set) {
        set.fds_bits = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private static func fdSet(_ fd: Int32, set: inout fd_set) {
        let intOffset = Int(fd / 32)
        let bitOffset = Int(fd % 32)
        let mask = Int32(1) << bitOffset
        withUnsafeMutablePointer(to: &set.fds_bits) { ptr in
            ptr.withMemoryRebound(to: Int32.self, capacity: 32) { arr in
                arr[intOffset] |= mask
            }
        }
    }
}
