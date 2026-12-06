import Foundation

enum RemoteTool: String, CaseIterable, Identifiable, Codable {
    case ssh, sftp, vnc

    var id: Self { self }
    var title: String { rawValue.uppercased() }
    var port: Int { self == .vnc ? 5900 : 22 }

    var symbol: String {
        switch self {
        case .ssh: "terminal"
        case .sftp: "folder"
        case .vnc: "desktopcomputer"
        }
    }

    var purpose: String {
        switch self {
        case .ssh: "Open a secure shell."
        case .sftp: "Browse and transfer files."
        case .vnc: "View and control a remote desktop."
        }
    }
}

enum Authentication: String, CaseIterable, Identifiable {
    case password, privateKey

    var id: Self { self }
    var title: String { self == .password ? "Password" : "Private key" }
}

struct Connection: Identifiable, Hashable {
    var id = UUID()
    let tool: RemoteTool
    let host: String
    let port: Int
    let username: String
    let password: String
    let privateKey: String
    let passphrase: String
    var hostFingerprint: String?

    var arguments: [String: Any] {
        var values: [String: Any] = [
            "tool": tool.rawValue,
            "host": host,
            "port": port,
            "username": username,
            "password": password,
            "privateKey": privateKey,
            "passphrase": passphrase,
        ]
        if let hostFingerprint { values["hostFingerprint"] = hostFingerprint }
        return values
    }

    func withFingerprint(_ fingerprint: String) -> Self {
        var connection = self
        connection.hostFingerprint = fingerprint
        return connection
    }
}

struct HostIdentity: Identifiable {
    let fingerprint: String
    var id: String { fingerprint }
}

func readPrivateKey(from url: URL) throws -> String {
    let accessible = url.startAccessingSecurityScopedResource()
    defer { if accessible { url.stopAccessingSecurityScopedResource() } }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let data = try file.read(upToCount: 65537) ?? Data()
    guard !data.isEmpty, data.count <= 65536, let text = String(data: data, encoding: .utf8) else {
        throw KeyFileError.invalid
    }
    return text
}

private enum KeyFileError: LocalizedError {
    case invalid

    var errorDescription: String? {
        "Select a UTF-8 OpenSSH or PEM private key file up to 64 KB."
    }
}
