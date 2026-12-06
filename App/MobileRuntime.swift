import Foundation
import Observation
import UIKit

struct LoopbackEndpoint: Decodable, Equatable {
    let origin: URL
    let token: String

    var isValid: Bool {
        origin.scheme == "http" && origin.host == "127.0.0.1"
            && origin.port.map { (1...65535).contains($0) } == true
            && (origin.path.isEmpty || origin.path == "/")
            && origin.user == nil && origin.password == nil
            && origin.query == nil && origin.fragment == nil
            && (32...256).contains(token.utf8.count)
            && token.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
    }
}

@MainActor
@Observable
final class MobileRuntime {
    private(set) var endpoint: LoopbackEndpoint?
    private(set) var error: String?

    @ObservationIgnored private var readyFile: URL?
    @ObservationIgnored private var controlFile: URL?
    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored private var suspension: Task<Void, Never>?
    @ObservationIgnored private var wantsActive = false
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    func activate() {
        wantsActive = true
        guard endpoint == nil, activation == nil else { return }
        error = nil
        activation = Task {
            defer {
                activation = nil
                if Task.isCancelled && wantsActive { activate() }
            }
            if let suspension {
                await suspension.value
                self.suspension = nil
            }
            guard !Task.isCancelled else { return }

            do {
                if let controlFile {
                    try writeControl("active", to: controlFile)
                } else {
                    try launch()
                }

                for _ in 0..<150 {
                    if let readyFile,
                       let data = try? Data(contentsOf: readyFile),
                       let ready = try? JSONDecoder().decode(LoopbackEndpoint.self, from: data),
                       ready.isValid {
                        endpoint = ready
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                error = "The embedded connection service did not start."
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func suspend() {
        wantsActive = false
        activation?.cancel()
        endpoint = nil
        guard let controlFile, let readyFile, suspension == nil else { return }
        do {
            try writeControl("suspended", to: controlFile)
        } catch {
            self.error = error.localizedDescription
            return
        }

        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Close Entrance sessions") {
            Task { @MainActor in self.endBackgroundTask() }
        }
        suspension = Task {
            for _ in 0..<30 where FileManager.default.fileExists(atPath: readyFile.path) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func launch() throws {
        guard let script = Bundle.main.url(forResource: "server", withExtension: "js", subdirectory: "runtime") else {
            throw RuntimeError.missingServer
        }
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ).appending(path: "Entrance", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var supportDirectory = directory
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try supportDirectory.setResourceValues(resourceValues)

        let ready = directory.appending(path: "ready.json")
        let control = directory.appending(path: "control")
        if FileManager.default.fileExists(atPath: ready.path) {
            try FileManager.default.removeItem(at: ready)
        }
        try writeControl("active", to: control)
        readyFile = ready
        controlFile = control
        EntranceLaunchNode(["node", script.path, ready.path, control.path])
    }

    private func writeControl(_ state: String, to file: URL) throws {
        try Data(state.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

private enum RuntimeError: LocalizedError {
    case missingServer

    var errorDescription: String? {
        "The connection service is missing from this build."
    }
}
