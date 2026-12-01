import SwiftUI
import AppKit

struct ContentView: View {
    private static let extensionsSettingsURL = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences")!
    private static let sourceURL = URL(string: "https://github.com/GUP-SO/xcf-quicklook")!

    private var isInApplications: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }

    /// Where Quick Look extensions are switched on; System Settings moved them in macOS 15.
    private static var quickLookSettingsPath: String {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 15
            ? "System Settings → General → Login Items & Extensions → Quick Look"
            : "System Settings → Privacy & Security → Extensions → Quick Look"
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("XCF Quick Look")
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Adds Finder thumbnails and Quick Look previews for GIMP .xcf files.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            statusRow

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Previews not showing?")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("Open \(Self.quickLookSettingsPath) and enable XCF Quick Look.")
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Extensions Settings") {
                    NSWorkspace.shared.open(Self.extensionsSettingsURL)
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityHint("Opens System Settings at the extensions pane")
            }

            Divider()

            HStack {
                Link("Source code & help", destination: Self.sourceURL)
                Spacer()
                Text("Version \(version)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    @ViewBuilder private var statusRow: some View {
        let message = isInApplications
            ? "Installed. Select an .xcf file in Finder and press Space."
            : "Move XCF Quick Look to the Applications folder, then open it once."
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isInApplications ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isInApplications ? Color.green : Color.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isInApplications ? "Status: \(message)" : "Warning: \(message)")
    }
}
