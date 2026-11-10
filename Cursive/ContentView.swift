import SwiftUI

/// Writes a marker into the shared App Group so the keyboard's probe can try to read it.
/// Temporary: remove with `AppGroupProbe` once the result is recorded in `docs/decisions.md`.
enum AppGroupMarker {
    static let groupID = "group.net.willis936.cursive"

    static func write() -> String {
        let stamp = Date.now.formatted(date: .omitted, time: .standard)
        var lines: [String] = []

        if let defaults = UserDefaults(suiteName: groupID) {
            defaults.set("app@\(stamp)", forKey: "probe.writtenByApp")
            lines.append("Shared defaults: wrote app@\(stamp)")
        } else {
            lines.append("Shared defaults: unavailable")
        }

        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            do {
                try Data("app@\(stamp)".utf8).write(to: url.appending(path: "probe-from-app.txt"))
                lines.append("Shared file: wrote app@\(stamp)")
            } catch {
                lines.append("Shared file: \(error.localizedDescription)")
            }
            let fromKeyboard = url.appending(path: "probe-from-keyboard.txt")
            if let text = try? String(contentsOf: fromKeyboard, encoding: .utf8) {
                lines.append("Keyboard wrote: \"\(text)\"")
            } else {
                lines.append("Keyboard wrote: nothing")
            }
        } else {
            lines.append("Shared container: unavailable (check App Group / signing)")
        }
        return lines.joined(separator: "\n")
    }
}

struct ContentView: View {
    @State private var probeStatus = ""
    @State private var testText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Turn on the keyboard") {
                    Text("Settings → General → Keyboard → Keyboards → Add New Keyboard… → Cursive")
                    Text("Leave **Allow Full Access** off. Cursive never needs it.")
                        .foregroundStyle(.secondary)
                }

                Section("Try it") {
                    TextField("Type here", text: $testText, axis: .vertical)
                        .lineLimit(3 ... 6)
                }

                Section("App Group probe") {
                    Text(probeStatus.isEmpty ? "Not run yet" : probeStatus)
                        .font(.footnote.monospaced())
                    Button("Write marker again") {
                        probeStatus = AppGroupMarker.write()
                    }
                    Text("Open the keyboard after this runs. Its top bar shows what it could read and write.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Cursive")
        }
        .onAppear {
            probeStatus = AppGroupMarker.write()
        }
    }
}

#Preview {
    ContentView()
}
