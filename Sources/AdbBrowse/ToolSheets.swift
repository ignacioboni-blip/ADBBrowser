import SwiftUI

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "ADB Browser Help",
                        subtitle: "Tips, tools, and keyboard shortcuts",
                        icon: "questionmark.circle",
                        tint: .accentColor) {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        helpCard("Connections", icon: "wifi", tint: .blue, [
                            "The sidebar card shows whether your phone is connected via USB ADB or Wi-Fi ADB.",
                            "Use Connect over Wi-Fi (⇧⌘W) to pair via QR code or pairing code.",
                            "Diagnostics shows adb version, mDNS backend, devices, and remembered Wi-Fi endpoints."
                        ])
                        helpCard("Browsing Files", icon: "folder.fill", tint: .accentColor, [
                            "Double-click folders or symlinks to open; press Space to Quick Look files.",
                            "Pin frequent directories to Favorites and rename them from the sidebar context menu.",
                            "Use the filter bar toggles to switch hidden files, folders-first, and density."
                        ])
                        helpCard("Transfers", icon: "arrow.up.arrow.down.circle.fill", tint: .green, [
                            "Drag files out of list or gallery view straight into Finder to download.",
                            "Drop local files onto the window to upload, or drop APKs to install directly.",
                            "Click the tray icon in the status bar to inspect active and queued transfers."
                        ])
                        helpCard("Logcat", icon: "doc.text.magnifyingglass", tint: .purple, [
                            "Logcat streams live system-wide Android logs starting from when you open it.",
                            "Use Pause, Clear, level filters, Quiet mode, and text search to cut noise.",
                            "Closing the Logcat sheet automatically stops the stream."
                        ])
                        helpCard("APK Manager", icon: "shippingbox.fill", tint: .teal, [
                            "Lists installed packages and resolves app names and icons when aapt2 is installed.",
                            "Launch, Force Stop, Pull APK, Clear Data, or Uninstall any package.",
                            "Install new APKs from your Mac using Install APK… or drag-and-drop."
                        ])
                        helpCard("Root Access", icon: "lock.open.fill", tint: .orange, [
                            "The status bar displays whether commands run as plain adb, su, or adbd root.",
                            "System paths outside shared storage show a warm amber accent when using root.",
                            "Permission edits (⌘I) and root-only transfers stage transparently via /data/local/tmp."
                        ])
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TonalIconBadge(icon: "keyboard", tint: .secondary, side: 28)
                            Text("Keyboard Shortcuts")
                                .font(.headline)
                        }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                                  alignment: .leading, spacing: 8) {
                            shortcutRow("⌘K", "Command Palette")
                            shortcutRow("⌘F", "Filter Folder")
                            shortcutRow("Space", "Quick Look")
                            shortcutRow("⌘1 / 2 / 3", "List / Gallery / Map")
                            shortcutRow("⇧⌘G", "Go to Path")
                            shortcutRow("⇧⌘W", "Wi-Fi Pairing")
                            shortcutRow("⌘I", "Get Info")
                            shortcutRow("⇧⌘L", "Logcat")
                            shortcutRow("⇧⌘P", "APK Manager")
                        }
                    }
                    .padding(14)
                    .surfaceCard(cornerRadius: DS.cornerLarge)
                }
                .padding(18)
            }
        }
        .frame(width: 780, height: 640)
    }

    private func helpCard(_ title: String, icon: String, tint: Color, _ rows: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                TonalIconBadge(icon: icon, tint: tint, side: 28)
                Text(title).font(.headline)
            }
            VStack(alignment: .leading, spacing: 7) {
                ForEach(rows, id: \.self) { row in
                    HStack(alignment: .top, spacing: 7) {
                        Circle()
                            .fill(tint.opacity(0.65))
                            .frame(width: 5, height: 5)
                            .padding(.top, 5)
                        Text(row)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .surfaceCard(cornerRadius: DS.cornerLarge)
    }

    private func shortcutRow(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 7) {
            KeycapHint(text: keys)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct TransferDrawerView: View {
    @ObservedObject var model: BrowserViewModel
    @ObservedObject var transfers: TransferCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Transfers",
                        subtitle: transfers.hasAny ? "\(transfers.batches.count) batch(es)" : "Idle",
                        icon: "tray.full",
                        tint: model.accent) {
                if transfers.active != nil {
                    Button("Cancel Current", role: .destructive) { model.cancelCurrentTransfer() }
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }

            if !transfers.hasAny {
                EmptyStateView(
                    icon: "tray",
                    title: "No Active Transfers",
                    message: "Downloads and uploads between your Mac and device will appear here.",
                    tint: model.accent
                )
                .frame(width: 620, height: 360)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let transfer = transfers.active {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("ACTIVE")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)

                                HStack(spacing: 12) {
                                    TonalIconBadge(
                                        icon: transfer.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill",
                                        tint: model.accent,
                                        side: 38
                                    )
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(transfer.name)
                                                .font(.callout.weight(.semibold))
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer()
                                            if let fraction = transfer.fraction {
                                                Text("\(Int((fraction * 100).rounded()))%")
                                                    .font(.caption.weight(.semibold))
                                                    .monospacedDigit()
                                                    .foregroundStyle(model.accent)
                                            }
                                        }
                                        if let fraction = transfer.fraction {
                                            ProgressView(value: fraction).tint(model.accent)
                                        } else {
                                            ProgressView().controlSize(.small)
                                        }
                                        HStack(spacing: 8) {
                                            if let counter = transfer.counter {
                                                Text(counter)
                                            }
                                            if !transfer.speed.isEmpty {
                                                Text(transfer.speed).monospacedDigit()
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(14)
                                .surfaceCard(cornerRadius: DS.cornerLarge, tint: model.accent)
                            }
                        }

                        let queued = Array(transfers.batches.dropFirst(transfers.active == nil ? 0 : 1))
                        if !queued.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("QUEUED (\(queued.count))")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)

                                VStack(spacing: 6) {
                                    ForEach(queued) { batch in
                                        HStack(spacing: 10) {
                                            TonalIconBadge(
                                                icon: batch.isUpload ? "arrow.up.doc" : "arrow.down.doc",
                                                tint: .secondary,
                                                side: 30
                                            )
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(batch.title)
                                                    .font(.callout.weight(.medium))
                                                Text(batch.subtitle)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                            Spacer()
                                        }
                                        .padding(10)
                                        .surfaceCard(cornerRadius: DS.corner)
                                    }
                                }
                            }
                        }
                    }
                    .padding(18)
                }
                .frame(width: 620, height: 420)
            }
        }
        .tint(model.accent)
    }
}

struct ConnectionDiagnosticsView: View {
    @ObservedObject var model: BrowserViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var copiedSection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: "Connection Diagnostics",
                        subtitle: "ADB runtime, mDNS discovery, and saved Wi-Fi endpoints",
                        icon: "stethoscope",
                        tint: model.accent) {
                Button { model.reconnectWirelessNow() } label: {
                    Label("Reconnect Wi-Fi", systemImage: "wifi")
                }
                .help("Retry connecting remembered and mDNS Wi-Fi devices")
                Button { model.refreshDiagnostics() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh diagnostics")
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    diagnosticBlock("adb", icon: "terminal",
                                    model.diagnostics.adbPath + "\n\n" + model.diagnostics.adbVersion)
                    diagnosticBlock("mDNS Backend", icon: "bonjour",
                                    model.diagnostics.mdnsCheckOutput)
                    diagnosticBlock("Devices", icon: "iphone.gen3",
                                    model.diagnostics.devicesOutput)
                    diagnosticBlock("mDNS Services", icon: "antenna.radiowaves.left.and.right",
                                    model.diagnostics.mdnsOutput)
                    rememberedEndpointsBlock
                }
                .padding(18)
            }
        }
        .frame(width: 740, height: 600)
        .tint(model.accent)
        .onAppear { model.refreshDiagnostics() }
    }

    private var rememberedEndpointsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "wifi")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(model.accent)
                Text("Remembered Wi-Fi Endpoints")
                    .font(.subheadline.weight(.semibold))
            }

            if model.knownWirelessEndpoints.isEmpty {
                Text("No saved wireless endpoints.")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .surfaceCard(cornerRadius: DS.corner)
            } else {
                VStack(spacing: 6) {
                    ForEach(model.knownWirelessEndpoints, id: \.self) { endpoint in
                        HStack {
                            Image(systemName: "network")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(endpoint)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button("Forget", role: .destructive) {
                                model.forgetWireless(endpoint)
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .surfaceCard(cornerRadius: DS.corner)
                    }
                }
            }
        }
    }

    private func diagnosticBlock(_ title: String, icon: String, _ text: String) -> some View {
        let isCopied = copiedSection == title
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(model.accent)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copiedSection = title
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        if copiedSection == title { copiedSection = nil }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        if isCopied { Text("Copied") }
                    }
                    .font(.caption)
                    .foregroundStyle(isCopied ? Color.green : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("Copy output")
            }

            Text(text.isEmpty ? "No output" : text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(text.isEmpty ? .tertiary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .surfaceCard(cornerRadius: DS.corner)
        }
    }
}

struct LogcatView: View {
    @ObservedObject var model: BrowserViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var copiedLogs = false

    private let levels = ["All", "V", "D", "I", "W", "E", "F"]

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Logcat",
                        subtitle: model.isLogcatRunning ? "Streaming live device logs" : "Stream paused",
                        icon: "doc.text.magnifyingglass",
                        tint: model.accent) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isLogcatRunning ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(model.isLogcatRunning ? "Live" : "Paused")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(model.isLogcatRunning ? Color.green : Color.orange)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill((model.isLogcatRunning ? Color.green : Color.orange).opacity(0.14))
                )

                Button {
                    model.isLogcatRunning ? model.stopLogcat() : model.startLogcat()
                } label: {
                    Image(systemName: model.isLogcatRunning ? "pause.fill" : "play.fill")
                }
                .help(model.isLogcatRunning ? "Pause stream" : "Resume stream")

                Button {
                    let all = model.filteredLogcatLines.map(\.text).joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(all, forType: .string)
                    copiedLogs = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        copiedLogs = false
                    }
                } label: {
                    Image(systemName: copiedLogs ? "checkmark" : "doc.on.doc")
                }
                .disabled(model.filteredLogcatLines.isEmpty)
                .help("Copy visible logs")

                Button { model.clearLogcat() } label: {
                    Image(systemName: "trash")
                }
                .help("Clear logs")

                Button("Done") {
                    model.stopLogcat()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 10) {
                SearchPillField(icon: "line.3.horizontal.decrease.circle",
                                placeholder: "Filter logs by text or tag…",
                                text: $model.logcatFilter,
                                tint: model.accent)
                Picker("Level", selection: $model.logcatLevel) {
                    ForEach(levels, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 268)
                Toggle("Quiet", isOn: $model.quietLogcat)
                    .toggleStyle(.checkbox)
                    .help("Hide known noisy system tags")
                Text("\(model.filteredLogcatLines.count) lines")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 62, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            ScrollViewReader { proxy in
                ZStack {
                    if model.filteredLogcatLines.isEmpty {
                        EmptyStateView(
                            icon: "doc.text.magnifyingglass",
                            title: "No Matching Logs",
                            message: model.isLogcatRunning
                                ? "Waiting for matching live log entries from the device."
                                : "Logcat stream is paused.",
                            tint: model.accent
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(model.filteredLogcatLines) { line in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(line.level)
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(color(for: line.level))
                                            .frame(width: 18, height: 16)
                                            .background(
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .fill(color(for: line.level).opacity(0.14))
                                            )
                                        Text(line.text)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(color(for: line.level))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .id(line.id)
                                }
                            }
                            .padding(10)
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                    }
                }
                .onChange(of: model.filteredLogcatLines.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .frame(width: 960, height: 640)
        .tint(model.accent)
        .onAppear {
            if !model.isLogcatRunning { model.startLogcat() }
        }
        .onDisappear {
            model.stopLogcat()
        }
    }

    private func color(for level: String) -> Color {
        switch level {
        case "E", "F": return .red
        case "W": return .orange
        case "I": return .blue
        case "D": return .primary
        default: return .secondary
        }
    }
}

struct ApkManagerView: View {
    @ObservedObject var model: BrowserViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var pending: PendingAction?

    struct PendingAction: Identifiable {
        enum Kind { case clearData, uninstall }
        let id = UUID()
        let kind: Kind
        let package: AndroidPackage
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "APK Manager",
                        subtitle: "\(model.filteredPackages.count) app(s) shown",
                        icon: "shippingbox",
                        tint: model.accent) {
                Button { model.installApkViaPanel() } label: {
                    Label("Install APK…", systemImage: "plus")
                }
                .help("Install an APK from your Mac")
                Button { model.loadPackages() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh package list")
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 12) {
                SearchPillField(placeholder: "Filter by app name or package ID…",
                                text: $model.packageFilter,
                                tint: model.accent)
                Toggle("Third-party only", isOn: $model.packageScopeThirdPartyOnly)
                    .toggleStyle(.checkbox)
                    .onChange(of: model.packageScopeThirdPartyOnly) { _, _ in model.loadPackages() }
                if model.isLoadingPackages {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)

            if model.aapt2Missing {
                CalloutBanner(
                    icon: "info.circle",
                    message: "App names and icons require aapt2 from Android build-tools (install via Android Studio or sdkmanager \"build-tools;35.0.0\").",
                    tint: .orange
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .background(.bar)
            }

            Divider()

            ZStack {
                if model.isLoadingPackages && model.packages.isEmpty {
                    EmptyStateView(
                        icon: "shippingbox",
                        title: "Loading Apps",
                        message: "Reading installed packages from the device…",
                        tint: model.accent
                    ) {
                        ProgressView().controlSize(.regular)
                    }
                } else if model.filteredPackages.isEmpty {
                    EmptyStateView(
                        icon: "app.dashed",
                        title: "No Apps Found",
                        message: model.packageFilter.isEmpty
                            ? "No packages matched this scope."
                            : "No packages match “\(model.packageFilter)”.",
                        tint: model.accent
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(model.filteredPackages) { package in
                                PackageRowView(model: model, package: package) { action in
                                    pending = PendingAction(kind: action, package: package)
                                }
                            }
                        }
                        .padding(14)
                    }
                }
            }
        }
        .frame(width: 880, height: 640)
        .tint(model.accent)
        .onAppear {
            if model.packages.isEmpty { model.loadPackages() }
        }
        .onDisappear {
            model.cancelPackageEnrichment()
        }
        .confirmationDialog(confirmTitle, isPresented: pendingShown) {
            switch pending?.kind {
            case .clearData:
                Button("Clear Data", role: .destructive) {
                    if let package = pending?.package { model.clearPackageData(package) }
                    pending = nil
                }
            case .uninstall:
                Button("Uninstall", role: .destructive) {
                    if let package = pending?.package { model.uninstallPackage(package) }
                    pending = nil
                }
            case nil:
                EmptyView()
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text(pending?.package.name ?? "")
        }
    }

    private var pendingShown: Binding<Bool> {
        Binding(
            get: { pending != nil },
            set: { if !$0 { pending = nil } }
        )
    }

    private var confirmTitle: String {
        guard let pending else { return "Confirm" }
        switch pending.kind {
        case .clearData: return "Clear app data?"
        case .uninstall: return "Uninstall app?"
        }
    }
}

private struct PackageIconView: View {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        return c
    }()

    let package: AndroidPackage
    let accent: Color

    private var cachedImage: NSImage? {
        guard let path = package.iconPath else { return nil }
        let key = path as NSString
        if let existing = Self.cache.object(forKey: key) { return existing }
        guard let loaded = NSImage(contentsOfFile: path) else { return nil }
        Self.cache.setObject(loaded, forKey: key)
        return loaded
    }

    var body: some View {
        Group {
            if let image = cachedImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(accent)
            }
        }
        .frame(width: 38, height: 38)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(accent.opacity(DS.tonalFaint))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 0.75)
        )
    }
}

private struct PackageRowView: View {
    @ObservedObject var model: BrowserViewModel
    let package: AndroidPackage
    let confirm: (ApkManagerView.PendingAction.Kind) -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            PackageIconView(package: package, accent: model.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(package.displayName)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(package.name)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(package.apkPath)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 10)
            HStack(spacing: 6) {
                Button { model.launchPackage(package) } label: {
                    Label("Launch", systemImage: "play.fill")
                }
                .buttonStyle(.bordered)
                .help("Launch app on device")

                Button { model.forceStopPackage(package) } label: {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.bordered)
                .help("Force stop")

                Button { model.pullApk(package) } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .help("Pull APK to Mac")

                Menu {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(package.name, forType: .string)
                    } label: {
                        Label("Copy Package ID", systemImage: "doc.on.doc")
                    }
                    Divider()
                    Button(role: .destructive) {
                        confirm(.clearData)
                    } label: {
                        Label("Clear App Data…", systemImage: "eraser")
                    }
                    Button(role: .destructive) {
                        confirm(.uninstall)
                    } label: {
                        Label("Uninstall App…", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 22, height: 18)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("More actions")
            }
            .controlSize(.small)
            .opacity(hovering ? 1 : 0.85)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                .fill(hovering ? model.accent.opacity(DS.tonalFaint) : DS.surfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                .strokeBorder(hovering ? model.accent.opacity(0.24) : DS.hairline, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
