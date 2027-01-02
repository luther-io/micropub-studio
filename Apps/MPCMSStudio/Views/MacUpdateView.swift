#if os(macOS)
import Foundation
import MPCMSKit
import Security
import SwiftUI

struct MacUpdateView: View {
    @Binding var request: Int
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var result: MacUpdate?
    @State private var failure: String?

    // Only Developer ID builds use the direct download channel.
    static let isSupported: Bool = {
        #if DEBUG
        return true
        #else
        var code: SecCode?
        var requirement: SecRequirement?
        let developerID = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(developerID as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        #endif
    }()

    private var installed: MacVersion? {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String,
              let build = info?["CFBundleVersion"] as? String else { return nil }
        return MacVersion(version: version, build: build)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let installed {
                Text("Installed: Micropub Studio \(installed.description)")
                    .foregroundStyle(.secondary)
            }
            Group {
                switch result {
                case .available(let version, _, _):
                    Text("Micropub Studio \(version.description) is available")
                case .current:
                    Text("You’re up to date.")
                case .noRelease:
                    Text("No public Mac release is available yet.")
                case nil:
                    if let failure {
                        Text(verbatim: failure)
                    } else {
                        ProgressView("Checking for updates…")
                            .controlSize(.small)
                    }
                }
            }
            .font(StudioTheme.friendlyHeadline)

            if case .available(_, let notes, _) = result {
                if !notes.isEmpty {
                    ScrollView {
                        Text(verbatim: notes)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .frame(height: 180)
                    .studioCard()
                }
                Text("Unzip the download, quit Studio, then replace the app in Applications.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Close") { dismissWindow(id: "updates") }
                    .keyboardShortcut(.cancelAction)
                if case .available(_, _, let url) = result {
                    Link("Download Update", destination: url)
                        .buttonStyle(.borderedProminent)
                } else if failure != nil {
                    Button("Try Again") { request += 1 }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 440, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: request) {
            result = nil
            failure = nil
            guard let installed else {
                failure = "Studio couldn’t read the installed version."
                return
            }
            do {
                let update = try await MacUpdate.check(installed: installed)
                guard !Task.isCancelled else { return }
                result = update
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
        }
    }
}
#endif
