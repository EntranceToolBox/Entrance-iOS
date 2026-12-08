import SwiftUI

struct AboutView: View {
    private static let nodeSource = URL(string: "https://github.com/nodejs-mobile/nodejs-mobile")!
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unavailable"
    }

    var body: some View {
        List {
            Section("Entrance") {
                LabeledContent("Version", value: version)
            }

            Section("Third-party open-source software") {
                Text("Node.js Mobile").font(.headline)
                Text("Entrance includes Node.js Mobile as its JavaScript runtime. The underlying Node.js runtime uses the MIT License. The bundled license includes copyright notices and additional terms for its third-party libraries.")
                Link("Node.js Mobile source", destination: Self.nodeSource)
                NavigationLink("Node.js Mobile license") {
                    NodeLicenseView()
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NodeLicenseView: View {
    private static let onlineLicense = URL(string: "https://github.com/nodejs-mobile/nodejs-mobile/blob/HEAD/LICENSE")!
    @State private var license: String?
    @State private var failedToLoad = false

    var body: some View {
        ScrollView {
            if let license {
                Text(verbatim: license)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if failedToLoad {
                Text("The bundled license could not be opened.")
                Link("View license online", destination: Self.onlineLicense)
            } else {
                ProgressView("Loading license")
            }
        }
        .padding(.horizontal)
        .navigationTitle("Node.js Mobile license")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let url = Bundle.main.privateFrameworksURL?
                .appendingPathComponent("NodeMobile.framework", isDirectory: true)
                .appendingPathComponent("LICENSE") {
                license = try? String(contentsOf: url, encoding: .utf8)
            }
            failedToLoad = license == nil
        }
    }
}
