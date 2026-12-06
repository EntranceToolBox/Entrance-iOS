import Foundation

struct RemoteFile: Decodable, Identifiable {
    let name: String
    let type: String
    let size: Int64?

    var id: String { name }
    var isDirectory: Bool { type == "folder" }

    var isSafeName: Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.contains("/") && !name.utf8.contains(0)
    }
}

struct SFTPServiceError: Decodable, LocalizedError {
    let error: String
    let code: String?
    let fingerprint: String?

    var errorDescription: String? { error }
}

struct SFTPClient {
    let endpoint: LoopbackEndpoint
    private let session = URLSession(configuration: .ephemeral)

    func connect(_ connection: Connection) async throws -> String {
        struct Reply: Decodable { let sessionId: String }
        var request = request("connect", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: connection.arguments)
        return try await decode(Reply.self, request).sessionId
    }

    func home(_ id: String) async throws -> String {
        struct Reply: Decodable { let path: String }
        return try await decode(Reply.self, request("home", id: id)).path
    }

    func list(_ id: String, path: String) async throws -> [RemoteFile] {
        struct Reply: Decodable { let files: [RemoteFile] }
        return try await decode(Reply.self, request("list", id: id, path: path)).files.filter(\.isSafeName)
    }

    func disconnect(_ id: String) async {
        _ = try? await send(request("disconnect", id: id, method: "POST"))
    }

    func createFolder(_ id: String, path: String) async throws {
        var request = request("mkdir", id: id, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["path": path])
        _ = try await send(request)
    }

    func remove(_ id: String, path: String, type: String) async throws {
        _ = try await send(request("delete", id: id, method: "DELETE", path: path, type: type))
    }

    func upload(_ id: String, path: String, from file: URL) async throws {
        var request = request("upload", id: id, method: "PUT", path: path)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.upload(for: request, fromFile: file, delegate: NoRedirects())
        try validate(response: response, errorBody: data)
    }

    func download(_ id: String, path: String, to file: URL) async throws {
        let request = request("download", id: id, path: path)
        let (temporary, response) = try await session.download(for: request, delegate: NoRedirects())
        defer { try? FileManager.default.removeItem(at: temporary) }
        let errorBody: Data
        if let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) {
            errorBody = Data()
        } else {
            let handle = try? FileHandle(forReadingFrom: temporary)
            errorBody = (try? handle?.read(upToCount: 65536)) ?? Data()
            try? handle?.close()
        }
        try validate(response: response, errorBody: errorBody)
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    private func request(
        _ action: String, id: String? = nil, method: String = "GET", path: String? = nil, type: String? = nil
    ) -> URLRequest {
        var url = endpoint.origin.appending(path: "api/sftp").appending(component: action)
        if let id { url = url.appending(component: id) }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        var query: [URLQueryItem] = []
        if let path { query.append(URLQueryItem(name: "path", value: path)) }
        if let type { query.append(URLQueryItem(name: "type", value: type)) }
        components.queryItems = query.isEmpty ? nil : query
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func decode<Reply: Decodable>(_ type: Reply.Type, _ request: URLRequest) async throws -> Reply {
        try JSONDecoder().decode(type, from: await send(request))
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request, delegate: NoRedirects())
        try validate(response: response, errorBody: data)
        return data
    }

    private func validate(response: URLResponse, errorBody: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if (200..<300).contains(http.statusCode) { return }
        if let error = try? JSONDecoder().decode(SFTPServiceError.self, from: errorBody) {
            throw error
        }
        throw SFTPServiceError(error: "File service returned HTTP \(http.statusCode).", code: nil, fingerprint: nil)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
