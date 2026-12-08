// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct RemoteFileRoot: Codable, Identifiable, Equatable {
    var id: String { path }
    let name: String
    let path: String
    let icon: String
}

struct RemoteFileEntry: Codable, Identifiable, Equatable {
    var id: String { path }
    let name: String
    let path: String
    let isDir: Bool
    let size: Int64
    let mtime: Int64
}

struct RemoteRootsResponse: Codable {
    let ok: Bool
    let receiveDir: String?
    let roots: [RemoteFileRoot]?
    let error: String?
}

struct RemoteListResponse: Codable {
    let ok: Bool
    let path: String?
    let parent: String?
    let entries: [RemoteFileEntry]?
    let error: String?
}

struct RemoteUploadResponse: Codable {
    let ok: Bool
    let name: String?
    let path: String?
    let size: Int64?
    let error: String?
}

enum FileTransferError: LocalizedError {
    case invalidUrl
    case serverError(String)
    case unauthorized
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidUrl: return "電腦位址格式不正確"
        case .serverError(let msg): return msg
        case .unauthorized: return "安全碼不正確，請輸入電腦端視窗顯示的 6 位數安全碼"
        case .invalidResponse: return "無法連接電腦檔案傳輸服務，請確認電腦已開啟「啟動檔案傳輸服務.bat」"
        }
    }
}

private final class TransferProgressDelegate: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var expectedDestination: URL?

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func setDownloadHandler(destination: URL, continuation: CheckedContinuation<URL, Error>) {
        self.expectedDestination = destination
        self.downloadContinuation = continuation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        onProgress(ratio)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        onProgress(ratio)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let dest = expectedDestination, let cont = downloadContinuation else { return }
        downloadContinuation = nil
        if let http = downloadTask.response as? HTTPURLResponse {
            if http.statusCode == 401 {
                cont.resume(throwing: FileTransferError.unauthorized)
                return
            }
            if http.statusCode >= 400 {
                cont.resume(throwing: FileTransferError.serverError("下載失敗 (HTTP \(http.statusCode))"))
                return
            }
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: location, to: dest)
            onProgress(1.0)
            cont.resume(returning: dest)
        } catch {
            cont.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, let cont = downloadContinuation {
            downloadContinuation = nil
            cont.resume(throwing: error)
        }
    }
}

final class FileTransferClient {
    private func makeURL(host: String, port: Int, path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        comps.port = port
        comps.path = path
        if !queryItems.isEmpty {
            comps.queryItems = queryItems
        }
        guard let url = comps.url else { throw FileTransferError.invalidUrl }
        return url
    }

    private func makeRequest(url: URL, method: String = "GET", token: String) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = method
        if !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-FlashLink-Token")
        }
        return req
    }

    func fetchRoots(host: String, port: Int, token: String) async throws -> (receiveDir: String, roots: [RemoteFileRoot]) {
        let url = try makeURL(host: host, port: port, path: "/api/roots")
        let req = makeRequest(url: url, token: token)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try validateHTTP(resp, data: data)
        let decoded = try JSONDecoder().decode(RemoteRootsResponse.self, from: data)
        guard decoded.ok else {
            throw FileTransferError.serverError(decoded.error ?? "無法取得電腦目錄")
        }
        return (decoded.receiveDir ?? "", decoded.roots ?? [])
    }

    func listDirectory(host: String, port: Int, token: String, path: String) async throws -> (path: String, parent: String, entries: [RemoteFileEntry]) {
        let url = try makeURL(host: host, port: port, path: "/api/list", queryItems: [
            URLQueryItem(name: "path", value: path)
        ])
        let req = makeRequest(url: url, token: token)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try validateHTTP(resp, data: data)
        let decoded = try JSONDecoder().decode(RemoteListResponse.self, from: data)
        guard decoded.ok else {
            throw FileTransferError.serverError(decoded.error ?? "讀取資料夾失敗")
        }
        return (decoded.path ?? path, decoded.parent ?? "", decoded.entries ?? [])
    }

    func uploadFile(
        host: String,
        port: Int,
        token: String,
        remoteDir: String,
        fileURL: URL,
        filename: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> RemoteUploadResponse {
        var items = [URLQueryItem(name: "name", value: filename)]
        if !remoteDir.isEmpty {
            items.append(URLQueryItem(name: "dir", value: remoteDir))
        }
        let url = try makeURL(host: host, port: port, path: "/api/upload", queryItems: items)
        var req = makeRequest(url: url, method: "POST", token: token)
        req.timeoutInterval = 3600
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let delegate = TransferProgressDelegate(onProgress: onProgress)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, resp) = try await session.upload(for: req, fromFile: fileURL)
        try validateHTTP(resp, data: data)
        let decoded = try JSONDecoder().decode(RemoteUploadResponse.self, from: data)
        guard decoded.ok else {
            throw FileTransferError.serverError(decoded.error ?? "上傳失敗")
        }
        onProgress(1.0)
        return decoded
    }

    func downloadFile(
        host: String,
        port: Int,
        token: String,
        remotePath: String,
        suggestedName: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let url = try makeURL(host: host, port: port, path: "/api/download", queryItems: [
            URLQueryItem(name: "path", value: remotePath)
        ])
        var req = makeRequest(url: url, method: "GET", token: token)
        req.timeoutInterval = 3600

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("FlashLinkDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let safeName = suggestedName.isEmpty ? "downloaded_file" : suggestedName
        let dest = tempDir.appendingPathComponent(safeName)

        let delegate = TransferProgressDelegate(onProgress: onProgress)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return try await withCheckedThrowingContinuation { cont in
            delegate.setDownloadHandler(destination: dest, continuation: cont)
            let task = session.downloadTask(with: req)
            task.resume()
        }
    }

    private func validateHTTP(_ resp: URLResponse, data: Data) throws {
        guard let http = resp as? HTTPURLResponse else {
            throw FileTransferError.invalidResponse
        }
        if http.statusCode == 401 {
            throw FileTransferError.unauthorized
        }
        if http.statusCode >= 400 {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = obj["error"] as? String {
                throw FileTransferError.serverError(err)
            }
            throw FileTransferError.serverError("伺服器錯誤 (HTTP \(http.statusCode))")
        }
    }
}
