// SPDX-License-Identifier: GPL-3.0-only
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FileTransferView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store = HostStore.shared

    let host: HostRecord

    @State private var targetAddress: String = ""
    @State private var portText: String = "47995"
    @State private var token: String = ""

    @State private var isConnected = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    @State private var roots: [RemoteFileRoot] = []
    @State private var currentPath: String = ""
    @State private var parentPath: String = ""
    @State private var entries: [RemoteFileEntry] = []

    @State private var transferLabel: String = ""
    @State private var transferProgress: Double = 0
    @State private var isTransferring = false

    @State private var showFileImporter = false
    @State private var showPhotoPicker = false
    @State private var shareFileURL: URL?

    private let client = FileTransferClient()
    private var accent: Color { store.settings.theme.accentColor }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                connectionCard
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 8)

                if isTransferring {
                    transferProgressBar
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }

                if let status = statusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(status)
                            .font(.caption)
                            .foregroundColor(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }

                if let err = errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.orange)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }

                if isConnected {
                    actionButtonsRow
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)

                    if !roots.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(roots) { root in
                                    Button {
                                        Task { await loadDirectory(root.path) }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: root.icon)
                                                .font(.caption)
                                            Text(root.name)
                                                .font(.caption.bold())
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(currentPath.lowercased() == root.path.lowercased() ? accent : Color(.secondarySystemGroupedBackground))
                                        .foregroundColor(currentPath.lowercased() == root.path.lowercased() ? .white : .primary)
                                        .clipShape(Capsule())
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                        }
                        .padding(.bottom, 8)
                    }

                    // Path breadcrumb bar
                    HStack(spacing: 8) {
                        if !parentPath.isEmpty {
                            Button {
                                Task { await loadDirectory(parentPath) }
                            } label: {
                                Image(systemName: "chevron.left.circle.fill")
                                    .font(.title3)
                                    .foregroundColor(accent)
                            }
                        }
                        Text(currentPath)
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        Button {
                            Task { await loadDirectory(currentPath) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.bold())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemGroupedBackground))

                    // File listing
                    if isLoading {
                        Spacer()
                        ProgressView("載入電腦目錄中...")
                        Spacer()
                    } else if entries.isEmpty {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.largeTitle)
                                .foregroundColor(.secondary)
                            Text("此資料夾為空")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    } else {
                        List {
                            ForEach(entries) { entry in
                                Button {
                                    if entry.isDir {
                                        Task { await loadDirectory(entry.path) }
                                    } else {
                                        Task { await download(entry) }
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: iconFor(entry))
                                            .font(.title3)
                                            .foregroundColor(entry.isDir ? .orange : accent)
                                            .frame(width: 28)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name)
                                                .font(.subheadline)
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            if !entry.isDir {
                                                Text(formatBytes(entry.size))
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: entry.isDir ? "chevron.right" : "arrow.down.circle")
                                            .font(.subheadline)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .disabled(isTransferring)
                            }
                        }
                        .listStyle(.plain)
                    }
                } else {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.left.arrow.right.circle.fill")
                            .font(.system(size: 46))
                            .foregroundColor(accent)
                        Text("雙向檔案傳輸")
                            .font(.headline)
                        Text("請先在電腦開啟「啟動檔案傳輸服務.bat」，輸入視窗顯示的 6 位數安全碼後按「連線」。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    Spacer()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("檔案傳輸 · \(host.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task { await uploadPickedFiles(urls) }
                case .failure(let err):
                    errorMessage = "選取檔案失敗：\(err.localizedDescription)"
                }
            }
            .sheet(isPresented: $showPhotoPicker) {
                PhotoLibraryPicker { urls in
                    Task { await uploadTemporaryFiles(urls) }
                }
            }
            .sheet(isPresented: Binding(
                get: { shareFileURL != nil },
                set: { if !$0 { shareFileURL = nil } }
            )) {
                if let url = shareFileURL {
                    ActivityShareSheet(items: [url])
                }
            }
            .onAppear {
                let savedHost = store.hosts.first(where: { $0.id == host.id }) ?? host
                if savedHost.isOnlineOnLan && !savedHost.lanAddress.isEmpty {
                    targetAddress = savedHost.lanAddress
                } else if !savedHost.directAddress.isEmpty {
                    targetAddress = savedHost.directAddress
                } else {
                    targetAddress = savedHost.lanAddress
                }
                portText = String(savedHost.fileTransferPort)
                token = savedHost.fileTransferToken
                if !targetAddress.isEmpty && !token.isEmpty {
                    Task { await connect() }
                }
            }
        }
    }

    private var connectionCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("電腦 IP (區網或 Tailscale)", text: $targetAddress)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .keyboardType(.asciiCapable)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)

                TextField("埠號", text: $portText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .keyboardType(.numberPad)
                    .frame(width: 66)
            }

            HStack(spacing: 8) {
                TextField("6 位數安全碼 (Token)", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .keyboardType(.numberPad)

                if !host.lanAddress.isEmpty && !host.directAddress.isEmpty {
                    Button(targetAddress == host.lanAddress ? "切遠端IP" : "切區網IP") {
                        targetAddress = (targetAddress == host.lanAddress) ? host.directAddress : host.lanAddress
                    }
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    Task { await connect() }
                } label: {
                    Text(isConnected ? "重連" : "連線")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(accent)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .disabled(targetAddress.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 10) {
            Button {
                showFileImporter = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.badge.plus")
                    Text("傳送檔案到電腦")
                        .font(.caption.bold())
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(accent)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .disabled(isTransferring)

            Button {
                showPhotoPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle.angled")
                    Text("傳送相片／影片")
                        .font(.caption.bold())
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.blue)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .disabled(isTransferring)
        }
    }

    private var transferProgressBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(transferLabel)
                    .font(.caption.bold())
                    .lineLimit(1)
                Spacer()
                Text("\(Int((transferProgress * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            ProgressView(value: transferProgress, total: 1.0)
                .tint(accent)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var activePort: Int {
        Int(portText.trimmingCharacters(in: .whitespaces)) ?? 47995
    }

    private func connect() async {
        errorMessage = nil
        statusMessage = nil
        isLoading = true
        defer { isLoading = false }

        let addr = targetAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try await client.fetchRoots(host: addr, port: activePort, token: tok)
            roots = res.roots
            isConnected = true
            // Save token & port to HostRecord
            if var updated = store.hosts.first(where: { $0.id == host.id }) {
                updated.fileTransferPort = activePort
                updated.fileTransferToken = tok
                store.updateHost(updated)
            }
            await loadDirectory(res.receiveDir)
        } catch {
            isConnected = false
            errorMessage = error.localizedDescription
        }
    }

    private func loadDirectory(_ path: String) async {
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }
        do {
            let res = try await client.listDirectory(
                host: targetAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                port: activePort,
                token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                path: path
            )
            currentPath = res.path
            parentPath = res.parent
            entries = res.entries
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uploadPickedFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        errorMessage = nil
        statusMessage = nil
        isTransferring = true
        defer { isTransferring = false }

        var uploadedCount = 0
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let name = url.lastPathComponent
                transferLabel = "上傳中：\(name)"
                transferProgress = 0
                _ = try await client.uploadFile(
                    host: targetAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                    port: activePort,
                    token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                    remoteDir: currentPath,
                    fileURL: url,
                    filename: name
                ) { p in
                    Task { @MainActor in transferProgress = p }
                }
                uploadedCount += 1
            } catch {
                errorMessage = "上傳失敗：\(error.localizedDescription)"
                break
            }
        }
        if uploadedCount > 0 {
            statusMessage = "已傳送 \(uploadedCount) 個檔案到電腦"
            await loadDirectory(currentPath)
        }
    }

    private func uploadTemporaryFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        errorMessage = nil
        statusMessage = nil
        isTransferring = true
        defer {
            isTransferring = false
            for u in urls { try? FileManager.default.removeItem(at: u) }
        }

        var uploadedCount = 0
        for url in urls {
            do {
                let name = url.lastPathComponent
                transferLabel = "上傳中：\(name)"
                transferProgress = 0
                _ = try await client.uploadFile(
                    host: targetAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                    port: activePort,
                    token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                    remoteDir: currentPath,
                    fileURL: url,
                    filename: name
                ) { p in
                    Task { @MainActor in transferProgress = p }
                }
                uploadedCount += 1
            } catch {
                errorMessage = "上傳失敗：\(error.localizedDescription)"
                break
            }
        }
        if uploadedCount > 0 {
            statusMessage = "已傳送 \(uploadedCount) 個相片／影片到電腦"
            await loadDirectory(currentPath)
        }
    }

    private func download(_ entry: RemoteFileEntry) async {
        errorMessage = nil
        statusMessage = nil
        isTransferring = true
        transferLabel = "下載中：\(entry.name)"
        transferProgress = 0
        defer { isTransferring = false }

        do {
            let localURL = try await client.downloadFile(
                host: targetAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                port: activePort,
                token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                remotePath: entry.path,
                suggestedName: entry.name
            ) { p in
                Task { @MainActor in transferProgress = p }
            }
            statusMessage = "已下載：\(entry.name)"
            shareFileURL = localURL
        } catch {
            errorMessage = "下載失敗：\(error.localizedDescription)"
        }
    }

    private func iconFor(_ entry: RemoteFileEntry) -> String {
        if entry.isDir { return "folder.fill" }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "png", "gif", "heic", "webp": return "photo.fill"
        case "mp4", "mov", "mkv", "avi": return "film.fill"
        case "mp3", "wav", "flac", "m4a": return "music.note"
        case "zip", "rar", "7z", "tar", "gz": return "doc.zipper"
        case "pdf": return "doc.richtext.fill"
        case "exe", "msi", "bat": return "terminal.fill"
        default: return "doc.fill"
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - PHPicker Wrapper (iOS 15+ Photos & Videos without permission prompt)

private struct PhotoLibraryPicker: UIViewControllerRepresentable {
    let onPicked: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 10
        config.filter = .any(of: [.images, .videos])
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([URL]) -> Void
        init(onPicked: @escaping ([URL]) -> Void) { self.onPicked = onPicked }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { return }

            let group = DispatchGroup()
            var copiedURLs: [URL] = []
            let lock = NSLock()
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("FlashLinkPhotoUploads", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

            for item in results {
                let provider = item.itemProvider
                guard let typeId = provider.registeredTypeIdentifiers.first else { continue }
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: typeId) { url, _ in
                    defer { group.leave() }
                    guard let url else { return }
                    let dest = tmpDir.appendingPathComponent("\(UUID().uuidString.prefix(6))_\(url.lastPathComponent)")
                    if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                        lock.lock()
                        copiedURLs.append(dest)
                        lock.unlock()
                    }
                }
            }

            group.notify(queue: .main) {
                self.onPicked(copiedURLs)
            }
        }
    }
}

// MARK: - Native iOS Share / Save Sheet

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
