import SwiftUI
import UniformTypeIdentifiers

@main
struct EntranceApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var runtime = MobileRuntime()

    var body: some Scene {
        WindowGroup {
            ConnectionsView(runtime: runtime)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { runtime.activate() }
                    if phase == .background { runtime.suspend() }
                }
        }
    }
}

private struct ConnectionsView: View {
    let runtime: MobileRuntime
    @State private var tool: RemoteTool = .ssh
    @State private var host = ""
    @State private var username = ""
    @State private var port = ""
    @State private var authentication: Authentication = .password
    @State private var password = ""
    @State private var privateKey = ""
    @State private var passphrase = ""
    @State private var importedName: String?
    @State private var showingKeyImporter = false
    @State private var showingKeyEditor = false
    @State private var keyError: String?
    @State private var session: Connection?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) { configurationForm }
            .navigationTitle("Entrance")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", systemImage: "arrow.right.circle", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canConnect)
                }
            }
            .navigationDestination(item: $session) { connection in
                RemoteSession(connection: connection, runtime: runtime)
            }
            .onChange(of: tool) { _, _ in
                port = ""
                password = ""
                privateKey = ""
                passphrase = ""
                importedName = nil
            }
            .fileImporter(isPresented: $showingKeyImporter, allowedContentTypes: [.item]) { result in
                do {
                    let url = try result.get()
                    privateKey = try readPrivateKey(from: url)
                    importedName = url.lastPathComponent
                } catch {
                    keyError = error.localizedDescription
                }
            }
            .sheet(isPresented: $showingKeyEditor) {
                KeyEditor(key: $privateKey, importedName: $importedName)
            }
            .alert("Private key import", isPresented: Binding(
                get: { keyError != nil },
                set: { if !$0 { keyError = nil } }
            )) {
                Button("OK") { keyError = nil }
            } message: {
                Text(keyError ?? "")
            }
        }
    }

    private var configurationForm: some View {
        Form {
            Section {
                Picker("Protocol", selection: $tool) {
                    ForEach(RemoteTool.allCases) { tool in
                        Text(tool.title).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                Label(tool.purpose, systemImage: tool.symbol)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Section("Server") {
                TextField("Hostname or IP address", text: $host)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Host")
                LabeledContent("Port") {
                    TextField(String(tool.port), text: $port)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Port")
                }
                if tool != .vnc {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            Section("Authentication") {
                if tool == .vnc {
                    SecureField("Password (optional)", text: $password)
                        .textContentType(.password)
                } else {
                    Picker("Method", selection: $authentication) {
                        ForEach(Authentication.allCases) { method in
                            Text(method.title).tag(method)
                        }
                    }
                    if authentication == .password {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                    } else {
                        Button {
                            showingKeyImporter = true
                        } label: {
                            Label(importedName ?? "Import private key", systemImage: "doc.badge.plus")
                        }
                        Button {
                            showingKeyEditor = true
                        } label: {
                            Label(privateKey.isEmpty ? "Enter private key" : "Edit private key", systemImage: "pencil")
                        }
                        SecureField("Passphrase (optional)", text: $passphrase)
                    }
                }
            }

            if let error = runtime.error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Button("Retry service", action: runtime.activate)
                }
            } else if runtime.endpoint == nil {
                Section { ProgressView("Starting connection service") }
            }
        }
    }

    private var targetPort: Int? {
        if port.isEmpty { return tool.port }
        guard let value = Int(port), (1...65535).contains(value) else { return nil }
        return value
    }

    private var canConnect: Bool {
        guard runtime.endpoint != nil,
              !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              targetPort != nil else { return false }
        if tool == .vnc { return true }
        guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return authentication == .password ? !password.isEmpty : !privateKey.isEmpty
    }

    private func connect() {
        guard let targetPort else { return }
        let usesKey = tool != .vnc && authentication == .privateKey
        session = Connection(
            tool: tool,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: targetPort,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: usesKey ? "" : password,
            privateKey: usesKey ? privateKey : "",
            passphrase: usesKey ? passphrase : ""
        )
        password = ""
        privateKey = ""
        passphrase = ""
        importedName = nil
    }
}

private struct KeyEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var key: String
    @Binding var importedName: String?
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft)
                .font(.system(.body, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding()
                .accessibilityLabel("OpenSSH or PEM private key")
                .navigationTitle("Private key")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            if draft != key { importedName = nil }
                            key = draft
                            dismiss()
                        }
                        .disabled(draft.utf8.count > 65536)
                    }
                }
        }
        .onAppear { draft = key }
    }
}

private struct RemoteSession: View {
    let connection: Connection
    let runtime: MobileRuntime

    var body: some View {
        Group {
            if let endpoint = runtime.endpoint {
                if connection.tool == .sftp {
                    SFTPBrowser(connection: connection, endpoint: endpoint)
                } else {
                    RemoteConsole(connection: connection, endpoint: endpoint)
                }
            } else if let error = runtime.error {
                ContentUnavailableView {
                    Label("Connection service unavailable", systemImage: "exclamationmark.circle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry service", action: runtime.activate)
                }
            } else {
                ProgressView("Restoring connection service")
            }
        }
        .navigationTitle(connection.host)
        .navigationBarTitleDisplayMode(.inline)
    }
}
