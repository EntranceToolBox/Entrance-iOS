import SwiftUI
import WebKit

struct RemoteConsole: View {
    let connection: Connection
    let endpoint: LoopbackEndpoint
    @State private var currentFingerprint: String?
    @State private var hostIdentity: HostIdentity?
    @State private var event = ConsoleEvent(status: "connecting")
    @State private var webID = UUID()
    @State private var command: ConsoleCommand?
    @State private var controlActive = false
    @State private var wantsDesktopText = false
    @State private var desktopText = ""

    var body: some View {
        VStack(spacing: 0) {
            if event.status != "connected" {
                HStack(spacing: 10) {
                    if event.status == "connecting" {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "exclamationmark.circle")
                    }
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if hostIdentity == nil && event.status != "connecting" {
                        Button("Reconnect") { resetConsole() }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.bar)
            }
            ConsoleWebView(
                endpoint: endpoint,
                connection: currentFingerprint.map(connection.withFingerprint) ?? connection,
                command: command,
                receive: receive
            )
            .id(webID)
            .accessibilityLabel(connection.tool == .ssh ? "SSH console" : "Remote desktop")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Session controls", systemImage: connection.tool == .ssh ? "keyboard" : "ellipsis.circle") {
                    if connection.tool == .ssh {
                        Button(controlActive ? "Release Control" : "Hold Control", systemImage: "control") {
                            controlActive.toggle()
                            command = ConsoleCommand(value: controlActive ? "ctrl-on" : "ctrl-off")
                        }
                        Button("Control-C") { command = ConsoleCommand(value: "ctrl-c") }
                        Button("Escape") { command = ConsoleCommand(value: "esc") }
                        Button("Tab") { command = ConsoleCommand(value: "tab") }
                    } else {
                        Button("Type text", systemImage: "keyboard") {
                            desktopText = ""
                            wantsDesktopText = true
                        }
                        Button("Send Control-Alt-Delete") { command = ConsoleCommand(value: "ctrl-alt-del") }
                    }
                }
                .disabled(event.status != "connected")
            }
        }
        .alert("Type on remote desktop", isPresented: $wantsDesktopText) {
            TextField("Text", text: $desktopText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Send") {
                command = ConsoleCommand(value: "desktop-text", text: desktopText)
                desktopText = ""
            }
            .disabled(desktopText.isEmpty)
            Button("Cancel", role: .cancel) { desktopText = "" }
        }
        .alert("Verify server identity", isPresented: Binding(
            get: { hostIdentity != nil },
            set: { if !$0 { hostIdentity = nil } }
        ), presenting: hostIdentity) { host in
            Button("Trust and connect") {
                currentFingerprint = host.fingerprint
                resetConsole()
            }
            Button("Cancel", role: .cancel) { hostIdentity = nil }
        } message: { host in
            Text("Compare this fingerprint with your server before trusting it.\n\n\(host.fingerprint)")
        }
    }

    private var statusText: String {
        switch event.status {
        case "connecting": "Connecting"
        case "disconnected": "Session disconnected"
        default: event.message.isEmpty ? "Connection failed" : event.message
        }
    }

    private func receive(_ event: ConsoleEvent) {
        if event.status == "controlOff" {
            controlActive = false
            return
        }
        self.event = event
        if event.code == "HOST_KEY_UNTRUSTED", !event.fingerprint.isEmpty {
            hostIdentity = HostIdentity(fingerprint: event.fingerprint)
        }
    }

    private func resetConsole() {
        event = ConsoleEvent(status: "connecting")
        controlActive = false
        command = nil
        webID = UUID()
    }
}

private struct ConsoleCommand: Equatable {
    let id = UUID()
    let value: String
    var text = ""
}

private struct ConsoleEvent {
    let status: String
    var message = ""
    var code = ""
    var fingerprint = ""
}

private struct ConsoleWebView: UIViewRepresentable {
    let endpoint: LoopbackEndpoint
    let connection: Connection
    let command: ConsoleCommand?
    var receive: (ConsoleEvent) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(endpoint: endpoint, connection: connection, receive: receive)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "entranceEvents")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.load(URLRequest(url: endpoint.origin, cachePolicy: .reloadIgnoringLocalCacheData))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.receive = receive
        if let command, context.coordinator.lastCommand != command, context.coordinator.didFinish {
            context.coordinator.lastCommand = command
            webView.callAsyncJavaScript(
                "window.entranceCommand(command, text)",
                arguments: ["command": command.value, "text": command.text], in: nil, in: .page
            ) { _ in }
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.dismantled = true
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "entranceEvents")
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let endpoint: LoopbackEndpoint
        let connection: Connection
        var receive: (ConsoleEvent) -> Void
        var lastCommand: ConsoleCommand?
        var didFinish = false
        var dismantled = false

        init(endpoint: LoopbackEndpoint, connection: Connection, receive: @escaping (ConsoleEvent) -> Void) {
            self.endpoint = endpoint
            self.connection = connection
            self.receive = receive
        }

        private func isLocalPage(_ url: URL?) -> Bool {
            guard let url else { return false }
            return url.scheme == endpoint.origin.scheme
                && url.host == endpoint.origin.host && url.port == endpoint.origin.port
                && (url.path.isEmpty || url.path == "/")
                && url.query == nil && url.fragment == nil && url.user == nil && url.password == nil
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let allowed = navigationAction.targetFrame?.isMainFrame == true
                && isLocalPage(navigationAction.request.url)
            decisionHandler(allowed ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !dismantled, isLocalPage(webView.url), !didFinish else { return }
            didFinish = true
            webView.callAsyncJavaScript(
                "await window.entranceConnect(token, connection)",
                arguments: ["token": endpoint.token, "connection": connection.arguments],
                in: nil, in: .page
            ) { [weak self] result in
                if case .failure = result {
                    self?.fail("Could not initialize the remote session.")
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            fail("Could not load the remote session.")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            fail("Could not reach the local connection service.")
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            fail("The remote view closed.")
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard !dismantled, message.frameInfo.isMainFrame, message.name == "entranceEvents",
                  origin.protocol == endpoint.origin.scheme, origin.host == endpoint.origin.host,
                  origin.port == endpoint.origin.port, isLocalPage(message.frameInfo.request.url),
                  let body = message.body as? [String: String], let status = body["status"],
                  ["connected", "disconnected", "error", "controlOff"].contains(status) else { return }
            receive(ConsoleEvent(
                status: status,
                message: body["message"] ?? "",
                code: body["code"] ?? "",
                fingerprint: body["fingerprint"] ?? ""
            ))
        }

        private func fail(_ message: String) {
            guard !dismantled else { return }
            receive(ConsoleEvent(status: "error", message: message))
        }
    }
}
