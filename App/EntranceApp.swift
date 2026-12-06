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
    @State private var path: [Destination] = []
    @State private var servers: [SavedServer] = []
    @State private var loading = true
    @State private var loadFailed = false

    private enum Destination: Hashable {
        case form(RemoteTool)
        case session(Connection)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section("Saved servers") {
                    if loading {
                        ProgressView("Loading saved servers")
                    } else if loadFailed {
                        Text("Could not open saved servers.").foregroundStyle(.secondary)
                        Button("Retry saved servers") { Task { await load() } }
                    } else if servers.isEmpty {
                        Text("No saved servers").foregroundStyle(.secondary)
                    }
                    ForEach(servers) { server in
                        NavigationLink(value: Destination.session(server.connection)) {
                            serverRow(server)
                        }
                    }
                }
                Section("New connection") {
                    ForEach(RemoteTool.allCases) { tool in
                        NavigationLink(value: Destination.form(tool)) {
                            Label(tool.title, systemImage: tool.symbol)
                        }
                    }
                }
            }
            .navigationTitle("Entrance")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Image("EntranceLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 31, height: 31)
                        .padding(2)
                        .background(Color(red: 0.93, green: 0.94, blue: 0.95), in: .rect(cornerRadius: 8))
                        .accessibilityHidden(true)
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .form(let tool):
                    ConnectionForm(runtime: runtime, tool: tool) { connection in
                        path.append(.session(connection))
                    } save: { server in
                        servers = try await SavedServerStore.shared.save(server)
                        loading = false
                        loadFailed = false
                        if path.last == .form(tool) { path.removeLast() }
                    }
                case .session(let connection):
                    RemoteSession(connection: connection, runtime: runtime)
                }
            }
            .task { await load() }
        }
    }

    private func serverRow(_ server: SavedServer) -> some View {
        let address = server.connection.homeAddress
        return HStack(spacing: 12) {
            Image(systemName: server.connection.tool.symbol)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityLabel(server.connection.tool.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(server.remark.isEmpty ? address : server.remark)
                    .font(.title3.bold())
                if !server.remark.isEmpty {
                    Text(address)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            servers = try await SavedServerStore.shared.load()
            loadFailed = false
        } catch {
            loadFailed = true
        }
    }
}

private struct ConnectionForm: View {
    let runtime: MobileRuntime
    let onConnect: (Connection) -> Void
    let save: (SavedServer) async throws -> Void
    @State private var tool: RemoteTool
    @State private var host = ""
    @State private var remark = ""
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
    @State private var saving = false
    @State private var saveFailed = false

    init(runtime: MobileRuntime, tool: RemoteTool, onConnect: @escaping (Connection) -> Void,
         save: @escaping (SavedServer) async throws -> Void) {
        self.runtime = runtime
        self.onConnect = onConnect
        self.save = save
        _tool = State(initialValue: tool)
    }

    var body: some View {
        configurationForm
            .navigationTitle(tool.title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", systemImage: "arrow.right.circle", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(runtime.endpoint == nil || !isValid || saving)
                }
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
            .alert("Could not save the server", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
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
                TextField("Remark (optional)", text: $remark)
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

            Section {
                Button("Save server", systemImage: "bookmark", action: saveServer)
                    .disabled(!isValid || saving)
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

    private var isValid: Bool {
        guard !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              targetPort != nil else { return false }
        if tool == .vnc { return true }
        guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if authentication == .password { return !password.isEmpty }
        return !privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && privateKey.utf8.count <= 65536
    }

    private func makeConnection() -> Connection? {
        guard isValid, let targetPort else { return nil }
        let usesKey = tool != .vnc && authentication == .privateKey
        return Connection(
            tool: tool,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: targetPort,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: usesKey ? "" : password,
            privateKey: usesKey ? privateKey : "",
            passphrase: usesKey ? passphrase : ""
        )
    }

    private func saveServer() {
        guard !saving, let connection = makeConnection() else { return }
        let server = SavedServer(connection: connection,
                                 remark: remark.trimmingCharacters(in: .whitespacesAndNewlines))
        saving = true
        Task {
            defer { saving = false }
            do {
                try await save(server)
            } catch {
                saveFailed = true
            }
        }
    }

    private func connect() {
        guard runtime.endpoint != nil, let connection = makeConnection() else { return }
        onConnect(connection)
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
