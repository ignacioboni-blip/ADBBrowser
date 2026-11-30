import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: BrowserViewModel
    @AppStorage("adbPath") private var adbPath = ""
    @AppStorage("defaultPath") private var defaultPath = "/sdcard"

    private let quickPaths = ["/sdcard", "/sdcard/Download", "/sdcard/DCIM", "/"]

    var body: some View {
        let resolved = AdbClient.resolveAdbPath()
        Form {
            Section {
                HStack(spacing: 8) {
                    TextField("adb binary", text: $adbPath, prompt: Text("Auto-detect"))
                        .font(.system(.body, design: .monospaced))
                        .onSubmit {
                            adbPath = adbPath.trimmingCharacters(in: .whitespacesAndNewlines)
                            model.start()
                        }
                    Button("Choose…") { chooseAdb() }
                }

                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(resolved != nil ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(resolved ?? "Not found")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(resolved != nil ? Color.secondary : Color.orange)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        model.start()
                    } label: {
                        Label("Reconnect ADB", systemImage: "arrow.clockwise")
                    }
                }
            } header: {
                Label("Android Debug Bridge", systemImage: "terminal")
            } footer: {
                Text("Leave blank to auto-detect from $ANDROID_HOME, $ANDROID_SDK_ROOT, ~/Library/Android/sdk, or Homebrew.")
            }

            Section {
                TextField("Start folder", text: $defaultPath)
                    .font(.system(.body, design: .monospaced))

                HStack(spacing: 6) {
                    Text("Presets:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(quickPaths, id: \.self) { path in
                        Button(path) { defaultPath = path }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }

                Picker("List & gallery density", selection: $model.density) {
                    ForEach(Density.allCases, id: \.self) { d in
                        Text(d.label).tag(d)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Label("Browsing & Appearance", systemImage: "macwindow")
            }
        }
        .formStyle(.grouped)
        .frame(width: 510)
        .padding(.bottom, 8)
        .tint(model.accent)
    }

    private func chooseAdb() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.prompt = "Use as adb"
        if panel.runModal() == .OK, let url = panel.url {
            adbPath = url.path
            model.start()
        }
    }
}
