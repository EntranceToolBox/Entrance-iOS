import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SFTPBrowser: View {
    let connection: Connection
    let endpoint: LoopbackEndpoint
    @State private var client: SFTPClient?
    @State private var sessionId: String?
    @State private var path = "/"
    @State private var files: [RemoteFile] = []
    @State private var busy = false
    @State private var visible = false
    @State private var problem: String?
    @State private var identity: HostIdentity?
    @State private var wantsUpload = false
    @State private var wantsNewFolder = false
    @State private var folderName = ""
    @State private var pendingRemoval: RemoteFile?
    @State private var export: ExportedFile?
    @State private var exportDirectory: URL?

    var body: some View {
        List { fileRows }
        .refreshable { await browse(path) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("File actions", systemImage: "ellipsis.circle") {
                    Button("Upload file", systemImage: "square.and.arrow.up") { wantsUpload = true }
                    Button("New folder", systemImage: "folder.badge.plus") {
                        folderName = ""
                        wantsNewFolder = true
                    }
                }
                .disabled(sessionId == nil || busy)
            }
        }
        .task(id: endpoint) {
            client = SFTPClient(endpoint: endpoint)
            await connect(connection)
        }
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            if let client, let sessionId {
                Task { await client.disconnect(sessionId) }
            }
            sessionId = nil
        }
        .fileImporter(isPresented: $wantsUpload, allowedContentTypes: [.item]) { result in
            Task {
                do { await upload(try result.get()) }
                catch { problem = error.localizedDescription }
            }
        }
        .sheet(item: $export, onDismiss: cleanExport) { file in
            FileExportPicker(file: file.url) { export = nil }
        }
        .alert("File transfer", isPresented: Binding(
            get: { problem != nil },
            set: { if !$0 { problem = nil } }
        )) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .alert("Verify server identity", isPresented: Binding(
            get: { identity != nil },
            set: { if !$0 { identity = nil } }
        ), presenting: identity) { host in
            Button("Trust and connect") { Task { await connect(connection.withFingerprint(host.fingerprint)) } }
            Button("Cancel", role: .cancel) { identity = nil }
        } message: { host in
            Text("Compare this fingerprint with your server before trusting it.\n\n\(host.fingerprint)")
        }
        .alert("New folder", isPresented: $wantsNewFolder) {
            TextField("Folder name", text: $folderName)
            Button("Create") { Task { await createFolder() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete remote item?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { file in
            Button("Delete \(file.name)", role: .destructive) { Task { await remove(file) } }
        }
    }

    @ViewBuilder
    private var fileRows: some View {
        if sessionId == nil {
            if busy {
                ProgressView("Connecting to SFTP")
            } else if identity == nil {
                Button("Connect") { Task { await connect(connection) } }
            }
        } else {
            Section {
                if path != "/" {
                    Button {
                        Task { await browse((path as NSString).deletingLastPathComponent) }
                    } label: {
                        Label("Parent folder", systemImage: "arrow.turn.left.up")
                    }
                }
                ForEach(files, content: fileRow)
                if files.isEmpty && !busy {
                    Text("No files").foregroundStyle(.secondary)
                }
                if busy {
                    ProgressView()
                }
            } header: {
                Text(path).textCase(nil)
            }
            .disabled(busy)
        }
    }

    private func fileRow(_ file: RemoteFile) -> some View {
        Button {
            Task {
                if file.isDirectory {
                    await browse(child(file.name))
                } else {
                    await save(file)
                }
            }
        } label: {
            LabeledContent {
                if !file.isDirectory, let size = file.size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .foregroundStyle(.secondary)
                }
            } label: {
                Label(file.name, systemImage: file.isDirectory ? "folder" : "doc")
            }
        }
        .swipeActions {
            Button("Delete", role: .destructive) {
                pendingRemoval = file
            }
        }
    }

    private func child(_ name: String) -> String {
        path == "/" ? "/\(name)" : "\(path)/\(name)"
    }

    private func connect(_ connection: Connection) async {
        guard let client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let id = try await client.connect(connection)
            do {
                let home = try await client.home(id)
                let entries = try await client.list(id, path: home)
                if Task.isCancelled || !visible {
                    await client.disconnect(id)
                    return
                }
                sessionId = id
                path = home
                files = entries
            } catch {
                await client.disconnect(id)
                throw error
            }
        } catch let error as SFTPServiceError where error.code == "HOST_KEY_UNTRUSTED" {
            if let fingerprint = error.fingerprint {
                identity = HostIdentity(fingerprint: fingerprint)
            } else {
                problem = error.localizedDescription
            }
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
    }

    private func browse(_ folder: String) async {
        guard let client, let sessionId, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let entries = try await client.list(sessionId, path: folder)
            path = folder
            files = entries
        } catch {
            problem = error.localizedDescription
        }
    }

    private func createFolder() async {
        let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RemoteFile(name: name, type: "folder", size: 0).isSafeName else {
            problem = "Enter a single folder name."
            return
        }
        await mutate { client, id in try await client.createFolder(id, path: child(name)) }
    }

    private func remove(_ file: RemoteFile) async {
        await mutate { client, id in try await client.remove(id, path: child(file.name), type: file.type) }
    }

    private func upload(_ source: URL) async {
        let name = source.lastPathComponent
        guard RemoteFile(name: name, type: "file", size: 0).isSafeName else {
            problem = "This file name cannot be uploaded."
            return
        }
        await mutate { client, id in
            let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
            let local = directory.appending(component: name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            try await Task.detached {
                let accessible = source.startAccessingSecurityScopedResource()
                defer { if accessible { source.stopAccessingSecurityScopedResource() } }
                try FileManager.default.copyItem(at: source, to: local)
            }.value
            try await client.upload(id, path: child(name), from: local)
        }
    }

    private func mutate(_ action: (SFTPClient, String) async throws -> Void) async {
        guard let client, let sessionId, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await action(client, sessionId)
            files = try await client.list(sessionId, path: path)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func save(_ file: RemoteFile) async {
        guard let client, let sessionId, !busy else { return }
        busy = true
        defer { busy = false }
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let location = directory.appending(component: file.name)
            try await client.download(sessionId, path: child(file.name), to: location)
            exportDirectory = directory
            export = ExportedFile(url: location)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            problem = error.localizedDescription
        }
    }

    private func cleanExport() {
        if let exportDirectory {
            try? FileManager.default.removeItem(at: exportDirectory)
        }
        exportDirectory = nil
    }
}

private struct ExportedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct FileExportPicker: UIViewControllerRepresentable {
    let file: URL
    let completed: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(completed: completed)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completed: () -> Void

        init(completed: @escaping () -> Void) {
            self.completed = completed
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completed()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            completed()
        }
    }
}
