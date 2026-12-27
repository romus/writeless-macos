import AppKit
import SwiftUI

/// The version and the notices section 5(d) of the GPL asks an interactive
/// program to show: the copyright, no warranty, the right to pass it on, and a
/// way to read the license.
struct LegalFooter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Version \(Bundle.main.shortVersion)")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("View License", action: showLicense)
                    .buttonStyle(.link)
            }
            Text(
                "\(Bundle.main.copyright). Free software under GPL-3.0-or-later, no warranty. "
                    + "You may redistribute it under the same license."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The file has no extension, so macOS has no default app for it and
    /// opening it needs one by name.
    private func showLicense() {
        guard let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
              let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
        else { return }
        NSWorkspace.shared.open([license], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }
}
