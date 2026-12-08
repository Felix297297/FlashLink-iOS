// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

/// Multiplexes FlashLink/Moonlight TCP (base-8, base-5, base, base+21) and
/// UDP (base+9, base+10, base+11) traffic over a single WebSocket (wss://) connection
/// to `tools/cf-tunnel-bridge/flashlink_ws_bridge.py` behind Cloudflare Tunnel.
///
/// Binary frame format:
/// [0] = type:
///   0x01 = TCP_OPEN  (flowId: UInt32 BE, portOffset: Int16 BE)
///   0x02 = TCP_DATA  (flowId: UInt32 BE, payload...)
///   0x03 = TCP_CLOSE (flowId: UInt32 BE)
///   0x04 = UDP_DATA  (routeIdx: UInt8 [0=base+9, 1=base+10, 2=base+11], payload...)
final class WssTunnelBridge {
    private let tunnelUrl: String
    private let accessToken: String
    private let basePort: Int

    private var wsTask: URLSessionWebSocketTask?
    private var session: URLSession?
    private var running = false
    private let lock = NSLock()

    private var tcpListenFds: [Int32] = []
    private var udpFds: [Int32] = []
    private var udpClientAddrs: [Int: sockaddr_in] = [:]
    private var tcpFlows: [UInt32: Int32] = [:]
    private var nextFlowId: UInt32 = 1

    private let tcpOffsets: [Int16] = [-8, -5, 0, 21]
    private let udpOffsets: [Int] = [9, 10, 11]

    init(tunnelUrl: String, accessToken: String = "", basePort: Int = 47989) {
        self.tunnelUrl = tunnelUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accessToken = accessToken
        self.basePort = basePort
    }

    func start() async throws -> (host: String, basePort: Int) {
        var wsString = tunnelUrl
        if wsString.hasPrefix("https://") {
            wsString = "wss://" + wsString.dropFirst("https://".count)
        } else if wsString.hasPrefix("http://") {
            wsString = "ws://" + wsString.dropFirst("http://".count)
        }
        guard let url = URL(string: wsString) else {
            throw WanRouteError.failed("無效的 Cloudflare / WSS 隧道網址")
        }

        var req = URLRequest(url: url, timeoutInterval: 10)
        if !accessToken.isEmpty {
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }

        let urlSession = URLSession(configuration: .default)
        let task = urlSession.webSocketTask(with: req)
        self.session = urlSession
        self.wsTask = task
        task.resume()

        // Verify WS connection is alive with a ping
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            task.sendPing { err in
                if let err {
                    cont.resume(throwing: WanRouteError.failed("無法連線至 WSS 隧道：\(err.localizedDescription)"))
                } else {
                    cont.resume()
                }
            }
        }

        try setupLocalSockets()
        running = true
        receiveLoop()
        startAcceptLoops()
        startUdpLoops()
        return ("127.0.0.1", basePort)
    }

    func stop() {
        lock.lock()
        running = false
        for fd in tcpListenFds { close(fd) }
        tcpListenFds.removeAll()
        for fd in udpFds { close(fd) }
        udpFds.removeAll()
        for (_, fd) in tcpFlows { close(fd) }
        tcpFlows.removeAll()
        lock.unlock()

        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func setupLocalSockets() throws {
        for offset in tcpOffsets {
            let port = basePort + Int(offset)
            let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { throw WanRouteError.failed("無法建立本地 TCP 監聽（\(port)）") }
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var addr = loopbackAddr(port: port)
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, listen(fd, 16) == 0 else {
                close(fd)
                throw WanRouteError.failed("本地埠 \(port) 已被佔用")
            }
            tcpListenFds.append(fd)
        }

        for offset in udpOffsets {
            let port = basePort + offset
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { throw WanRouteError.failed("無法建立本地 UDP 監聽（\(port)）") }
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var addr = loopbackAddr(port: port)
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else {
                close(fd)
                throw WanRouteError.failed("本地 UDP 埠 \(port) 已被佔用")
            }
            udpFds.append(fd)
        }
    }

    private func startAcceptLoops() {
        for (idx, listenFd) in tcpListenFds.enumerated() {
            let offset = tcpOffsets[idx]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                while let self, self.isRunning {
                    let clientFd = accept(listenFd, nil, nil)
                    if clientFd < 0 { break }
                    var one: Int32 = 1
                    setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                    setsockopt(clientFd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

                    self.lock.lock()
                    let flowId = self.nextFlowId
                    self.nextFlowId &+= 1
                    self.tcpFlows[flowId] = clientFd
                    self.lock.unlock()

                    var openFrame = Data(capacity: 7)
                    openFrame.append(0x01)
                    var fidBE = flowId.bigEndian
                    var offBE = offset.bigEndian
                    withUnsafeBytes(of: &fidBE) { openFrame.append(contentsOf: $0) }
                    withUnsafeBytes(of: &offBE) { openFrame.append(contentsOf: $0) }
                    self.sendFrame(openFrame)

                    self.readTcpFlow(flowId: flowId, fd: clientFd)
                }
            }
        }
    }

    private func readTcpFlow(flowId: UInt32, fd: Int32) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buf = [UInt8](repeating: 0, count: 16384)
            while let self, self.isRunning {
                let n = recv(fd, &buf, buf.count, 0)
                if n <= 0 { break }
                var frame = Data(capacity: 5 + n)
                frame.append(0x02)
                var fidBE = flowId.bigEndian
                withUnsafeBytes(of: &fidBE) { frame.append(contentsOf: $0) }
                frame.append(contentsOf: buf[0..<n])
                self.sendFrame(frame)
            }
            var closeFrame = Data(capacity: 5)
            closeFrame.append(0x03)
            var fidBE = flowId.bigEndian
            withUnsafeBytes(of: &fidBE) { closeFrame.append(contentsOf: $0) }
            self?.sendFrame(closeFrame)
            self?.closeFlow(flowId: flowId)
        }
    }

    private func startUdpLoops() {
        for (idx, fd) in udpFds.enumerated() {
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                var buf = [UInt8](repeating: 0, count: 16384)
                while let self, self.isRunning {
                    var src = sockaddr_in()
                    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &src) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            recvfrom(fd, &buf, buf.count, 0, sa, &len)
                        }
                    }
                    if n <= 0 { break }
                    self.lock.lock()
                    self.udpClientAddrs[idx] = src
                    self.lock.unlock()

                    var frame = Data(capacity: 2 + n)
                    frame.append(0x04)
                    frame.append(UInt8(idx))
                    frame.append(contentsOf: buf[0..<n])
                    self.sendFrame(frame)
                }
            }
        }
    }

    private func receiveLoop() {
        wsTask?.receive { [weak self] result in
            guard let self, self.isRunning else { return }
            switch result {
            case .success(let message):
                if case .data(let data) = message {
                    self.handleIncomingFrame(data)
                }
                self.receiveLoop()
            case .failure:
                self.stop()
            }
        }
    }

    private func handleIncomingFrame(_ data: Data) {
        guard let kind = data.first else { return }
        switch kind {
        case 0x02: // TCP_DATA
            guard data.count >= 5 else { return }
            let flowId = data[1..<5].withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            lock.lock()
            let fd = tcpFlows[flowId]
            lock.unlock()
            if let fd {
                let payload = data[5...]
                payload.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var sent = 0
                    while sent < payload.count {
                        let w = Darwin.send(fd, base.advanced(by: sent), payload.count - sent, 0)
                        if w <= 0 { break }
                        sent += w
                    }
                }
            }
        case 0x03: // TCP_CLOSE
            guard data.count >= 5 else { return }
            let flowId = data[1..<5].withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            closeFlow(flowId: flowId)
        case 0x04: // UDP_DATA
            guard data.count >= 2 else { return }
            let idx = Int(data[1])
            lock.lock()
            let fd = idx < udpFds.count ? udpFds[idx] : -1
            let addr = udpClientAddrs[idx]
            lock.unlock()
            if fd >= 0, var dst = addr {
                let payload = data[2...]
                payload.withUnsafeBytes { raw in
                    withUnsafePointer(to: &dst) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            _ = sendto(fd, raw.baseAddress, payload.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        default:
            break
        }
    }

    private func closeFlow(flowId: UInt32) {
        lock.lock()
        let fd = tcpFlows.removeValue(forKey: flowId)
        lock.unlock()
        if let fd { close(fd) }
    }

    private func sendFrame(_ data: Data) {
        wsTask?.send(.data(data)) { _ in }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func loopbackAddr(port: Int) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        return addr
    }
}
