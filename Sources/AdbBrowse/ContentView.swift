import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: BrowserViewModel

    @State private var sheet: SheetMode?
    @State private var isDropTargeted = false
    @State private var sidebarVisibility = NavigationSplitViewVisibility.all

    enum SheetMode: Identifiable {
        case newFolder
        case rename(RemoteFile)
        var id: String {
            switch self {
            case .newFolder: return "newFolder"
            case .rename(let f): return "rename:\(f.path)"
            }
        }
    }

    var body: some View {
        chrome
            .sheet(item: $sheet) { mode in sheetView(mode) }
            .sheet(item: $model.infoFile) { file in
                GetInfoSheet(file: file, model: model)
            }
            .sheet(isPresented: $model.isWifiWizardVisible) {
                WifiPairWizard(model: model)
            }
            .sheet(isPresented: $model.isDiagnosticsVisible) {
                ConnectionDiagnosticsView(model: model)
            }
            .sheet(isPresented: $model.isLogcatVisible) {
                LogcatView(model: model)
            }
            .sheet(isPresented: $model.isApkManagerVisible) {
                ApkManagerView(model: model)
            }
            .sheet(isPresented: $model.isHelpVisible) {
                HelpView()
            }
            .sheet(isPresented: $model.isTransferDrawerVisible) {
                TransferDrawerView(model: model, transfers: model.transfers)
            }
            .alert(item: $model.error) { err in
                Alert(title: Text("adb Error"), message: Text(err.message), dismissButton: .default(Text("OK")))
            }
            .confirmationDialog(
                model.conflictPrompt?.title ?? "Name conflicts",
                isPresented: conflictShown
            ) {
                Button("Replace", role: .destructive) { resolveConflict(.replace) }
                Button("Keep Both") { resolveConflict(.keepBoth) }
                Button("Skip Conflicting") { resolveConflict(.skip) }
                Button("Cancel", role: .cancel) { model.conflictPrompt = nil }
            } message: {
                Text((model.conflictPrompt?.names.prefix(6).joined(separator: ", ") ?? "")
                     + ((model.conflictPrompt?.names.count ?? 0) > 6 ? ", …" : ""))
            }
            .confirmationDialog(
                apkDialogTitle,
                isPresented: apkPromptShown
            ) {
                Button("Install on Phone") {
                    if let urls = model.apkPrompt {
                        model.apkPrompt = nil
                        model.installApks(urls)
                    }
                }
                Button("Copy to Current Folder") {
                    if let urls = model.apkPrompt {
                        model.apkPrompt = nil
                        model.upload(urls: urls)
                    }
                }
                Button("Cancel", role: .cancel) { model.apkPrompt = nil }
            } message: {
                Text(model.apkPrompt?.map(\.lastPathComponent).joined(separator: ", ") ?? "")
            }
            .confirmationDialog(
                "Delete \(model.pendingDeletion.count) item(s) from the device?",
                isPresented: deleteConfirmShown
            ) {
                Button("Delete", role: .destructive) { model.confirmDelete() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deletionSummary)
            }
            .onAppear { model.start() }
            .frame(minWidth: 940, minHeight: 540)
    }

    private var chrome: some View {
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            DeviceSidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 215, ideal: 236, max: 280)
        } detail: {
            detailContent
        }
        .tint(model.accent)
        .quickLookPreview($model.quickLookItem, in: model.quickLookItems)
        .toolbar { toolbarContent }
        .overlay(FlightOverlayHost(transfers: model.transfers, accent: model.accent))
    }

    private var deleteConfirmShown: Binding<Bool> {
        Binding(
            get: { !model.pendingDeletion.isEmpty },
            set: { if !$0 { model.pendingDeletion = [] } }
        )
    }

    private var conflictShown: Binding<Bool> {
        Binding(
            get: { model.conflictPrompt != nil },
            set: { if !$0 { model.conflictPrompt = nil } }
        )
    }

    private var apkPromptShown: Binding<Bool> {
        Binding(
            get: { model.apkPrompt != nil },
            set: { if !$0 { model.apkPrompt = nil } }
        )
    }

    private var apkDialogTitle: String {
        let count = model.apkPrompt?.count ?? 0
        let device = model.devices.first(where: { $0.serial == model.selectedSerial })?
            .model.replacingOccurrences(of: "_", with: " ") ?? "the device"
        return count == 1 ? "Install this APK on \(device)?" : "Install \(count) APKs on \(device)?"
    }

    private func resolveConflict(_ resolution: ConflictResolution) {
        guard let prompt = model.conflictPrompt else { return }
        model.conflictPrompt = nil
        prompt.resolve(resolution)
    }

    private var deletionSummary: String {
        model.pendingDeletion.map(\.name).prefix(8).joined(separator: ", ")
            + (model.pendingDeletion.count > 8 ? ", …" : "")
            + "\nThis cannot be undone."
    }

    private var detailContent: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if model.inRootTerritory {
                    LinearGradient(
                        colors: [.orange.opacity(0.85), .amberAccent.opacity(0.65), .orange.opacity(0.85)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 2.5)
                    .transition(.opacity)
                }
                if model.adbAvailable && model.selectedSerial != nil {
                    filterBar
                    Divider()
                }
                mainArea
                Divider()
                StatusBarView(model: model, transfers: model.transfers)
            }
            if model.inRootTerritory {
                Rectangle()
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1.5)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if model.isPaletteVisible {
                paletteOverlay
            }
        }
        .animation(.easeInOut(duration: 0.3), value: model.inRootTerritory)
    }

    @ViewBuilder
    private var mainArea: some View {
        if !model.adbAvailable {
            adbMissingView
        } else if model.selectedSerial == nil {
            noDeviceView
        } else {
            browser
        }
    }

    @ViewBuilder
    private var paletteOverlay: some View {
        Color.black.opacity(0.24)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.16)) { model.isPaletteVisible = false }
            }
            .transition(.opacity)
            .zIndex(1)
        CommandPaletteView(model: model, onNewFolder: { sheet = .newFolder })
            .padding(.top, 56)
            .transition(.scale(scale: 0.96, anchor: .top).combined(with: .opacity))
            .zIndex(2)
    }

    // MARK: - Filter & Quick View Bar

    @FocusState private var filterFocused: Bool

    private var filterBar: some View {
        HStack(spacing: 10) {
            SearchPillField(
                icon: "line.3.horizontal.decrease.circle",
                placeholder: "Filter this folder…",
                text: $model.filterText,
                tint: model.accent,
                focused: $filterFocused,
                onExit: {
                    model.filterText = ""
                    filterFocused = false
                }
            ) {
                if !model.filterText.isEmpty {
                    Text("\(model.visibleEntries.count) of \(model.entries.count)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    KeycapHint(text: "⌘F")
                }
            }
            .frame(maxWidth: 420)

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                FilterToggleButton(
                    icon: model.showHidden ? "eye.fill" : "eye",
                    label: "Hidden",
                    isActive: model.showHidden,
                    tint: model.accent
                ) {
                    model.showHidden.toggle()
                }
                .help("Show hidden dotfiles (⇧⌘.)")

                FilterToggleButton(
                    icon: model.foldersFirst ? "folder.fill" : "folder",
                    label: "Folders First",
                    isActive: model.foldersFirst,
                    tint: model.accent
                ) {
                    model.foldersFirst.toggle()
                }
                .help("Group folders at the top")

                FilterToggleButton(
                    icon: model.density == .compact ? "list.dash" : "rectangle.grid.1x2",
                    label: model.density.label,
                    isActive: model.density == .compact,
                    tint: model.accent
                ) {
                    model.density = model.density == .comfortable ? .compact : .comfortable
                }
                .help("Toggle Comfortable / Compact row density")

                let isStarred = !model.canBookmarkCurrentPath
                FilterToggleButton(
                    icon: isStarred ? "star.fill" : "star",
                    label: isStarred ? "Favorited" : "Favorite",
                    isActive: isStarred,
                    tint: .orange
                ) {
                    if isStarred {
                        model.removeBookmark(model.currentPath)
                    } else {
                        model.addBookmarkForCurrentPath()
                    }
                }
                .help(isStarred ? "Remove folder from Favorites" : "Pin folder to Favorites")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .onChange(of: model.filterFocusRequest) { _, _ in
            filterFocused = true
        }
    }

    // MARK: - Browser (list/grid/sunburst with zoom transitions)

    @State private var zoomScale: CGFloat = 1
    @State private var zoomOpacity: Double = 1

    private var browser: some View {
        Group {
            switch model.viewMode {
            case .list:
                fileTableArea
            case .grid:
                FileGridView(model: model) { files in
                    AnyView(contextMenu(files: files))
                }
            case .sunburst:
                SunburstView(model: model)
            }
        }
        .scaleEffect(zoomScale)
        .opacity(zoomOpacity)
        .onChange(of: model.navTick) { _, _ in
            zoomScale = model.navDirection == .forward ? 0.98 : 1.02
            zoomOpacity = 0.72
            withAnimation(.easeOut(duration: 0.16)) {
                zoomScale = 1
                zoomOpacity = 1
            }
        }
        .onKeyPress(.space) {
            let files = model.selectedFiles.filter { $0.type == .file }
            guard !files.isEmpty else { return .ignored }
            model.quickLook(files)
            return .handled
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                dropTargetOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: isDropTargeted)
    }

    private var dropTargetOverlay: some View {
        let folderName = (model.currentPath as NSString).lastPathComponent
        let destLabel = folderName.isEmpty ? "/" : folderName
        return ZStack {
            RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                .fill(model.accent.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                        .strokeBorder(model.accent.opacity(0.75), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                )
                .padding(8)

            VStack(spacing: 10) {
                TonalIconBadge(icon: "square.and.arrow.down.on.square", tint: model.accent, side: 48)
                Text("Drop to upload to “\(destLabel)”")
                    .font(.headline)
                Text("Files and folders will be copied · APK files can be installed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                    .strokeBorder(model.accent.opacity(0.30), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var fileTableArea: some View {
        if model.visibleEntries.isEmpty && !model.isBusy {
            if !model.filterText.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "No Matching Files",
                    message: "Nothing in this folder matches “\(model.filterText)”.",
                    tint: model.accent
                ) {
                    Button("Clear Filter") { model.filterText = "" }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                EmptyStateView(
                    icon: "folder",
                    title: "This Folder Is Empty",
                    message: "Drag files from Finder to upload here, or create a new folder.",
                    tint: model.accent
                ) {
                    Button("Upload Files…") { model.uploadViaPanel() }
                        .buttonStyle(.borderedProminent)
                    Button("New Folder…") { sheet = .newFolder }
                }
                .contextMenu { contextMenu(files: []) }
            }
        } else {
            fileTable
        }
    }

    private var fileTable: some View {
        let compact = model.density == .compact
        return Table(model.visibleEntries, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name) { file in
                HStack(spacing: 8) {
                    FileThumbView(file: file, model: model, side: compact ? 17 : 22)
                        .frame(width: compact ? 17 : 22, height: compact ? 17 : 22)
                    Text(file.name)
                        .fontWeight(file.isDirectory ? .medium : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let target = file.linkTarget {
                        Text("→ \(target)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(.vertical, compact ? 1 : 3)
                .draggable(file)
                .help("Drag to Finder to download")
            }
            .width(min: 220, ideal: 340)

            TableColumn("Size", value: \.sortableSize) { file in
                Text(file.sizeText)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 66, ideal: 84)

            TableColumn("Modified", value: \.modified) { file in
                Text(file.modified)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 124, ideal: 146)

            TableColumn("Permissions", value: \.permissions) { file in
                Text(file.permissions)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .width(min: 92, ideal: 104)

            TableColumn("Owner", value: \.owner) { file in
                Text("\(file.owner):\(file.group)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 84, ideal: 112)
        }
        .contextMenu(forSelectionType: RemoteFile.ID.self) { ids in
            contextMenu(files: model.entries.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            if ids.count == 1, let file = model.entries.first(where: { $0.id == ids.first }) {
                model.activate(file)
            }
        }
        .onDeleteCommand { model.requestDelete(model.selectedFiles) }
        .environment(\.defaultMinListRowHeight, compact ? 24 : 32)
    }

    @ViewBuilder
    private func contextMenu(files: [RemoteFile]) -> some View {
        if files.isEmpty {
            Button("New Folder…") { sheet = .newFolder }
            Button("Upload Files Here…") { model.uploadViaPanel() }
            if model.canPaste { Button("Paste") { model.paste() } }
            Divider()
            Button("Reload") { model.reload() }
        } else {
            if files.count == 1, let f = files.first {
                if f.isNavigable {
                    Button("Open") { model.activate(f) }
                } else {
                    Button("Download & Open") { model.downloadAndOpen(f) }
                }
                Divider()
            }
            if files.contains(where: { $0.type == .file }) {
                Button("Quick Look") { model.quickLook(files) }
            }
            Button("Download to Mac…") { model.download(files) }
            if files.count == 1, let f = files.first {
                Button("Get Info…") { model.infoFile = f }
            }
            Divider()
            Button("Copy") { model.copyToClipboard(files, cut: false) }
            Button("Cut (Move)") { model.copyToClipboard(files, cut: true) }
            if model.canPaste { Button("Paste") { model.paste() } }
            Divider()
            if files.count == 1, let f = files.first {
                Button("Rename…") { sheet = .rename(f) }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(f.path, forType: .string)
                }
            }
            Button("Delete", role: .destructive) { model.requestDelete(files) }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []   // only touched on the main queue
        let group = DispatchGroup()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                DispatchQueue.main.async {
                    if let url { urls.append(url) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { model.handleDroppedFiles(urls) }
        }
        return !providers.isEmpty
    }

    // MARK: - Streamlined Modern Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!model.canGoBack)
                .help("Back (⌘[)")
            Button { model.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!model.canGoForward)
                .help("Forward (⌘])")
            Button { model.goUp() } label: { Image(systemName: "arrow.up") }
                .disabled(!model.canGoUp)
                .help("Enclosing folder (⌘↑)")
        }

        ToolbarItem(placement: .principal) {
            BreadcrumbBar(model: model)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Picker("View", selection: $model.viewMode) {
                Image(systemName: "list.bullet").tag(ViewMode.list)
                Image(systemName: "square.grid.2x2").tag(ViewMode.grid)
                Image(systemName: "chart.pie").tag(ViewMode.sunburst)
            }
            .pickerStyle(.segmented)
            .help("List, Gallery, or Storage Map (⌘1 / ⌘2 / ⌘3)")

            if model.devices.count != 1 {
                Picker("Device", selection: $model.selectedSerial) {
                    if model.devices.isEmpty {
                        Text("No devices").tag(String?.none)
                    }
                    ForEach(model.devices) { d in
                        Text(d.displayName).tag(Optional(d.serial))
                            .selectionDisabled(!d.isUsable)
                    }
                }
                .frame(minWidth: 140)
                .help("Switch connected Android device")
            }

            Button { sheet = .newFolder } label: {
                Image(systemName: "folder.badge.plus")
            }
            .help("New folder")
            .disabled(model.selectedSerial == nil)

            Button { model.uploadViaPanel() } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .help("Upload files to current folder")
            .disabled(model.selectedSerial == nil)

            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                    model.isPaletteVisible.toggle()
                }
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .help("Command Palette & Search (⌘K)")

            Button { model.refreshDevices(); model.reload() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh devices and folder (⌘R)")

            Menu {
                Section("Device & Wireless") {
                    Button {
                        model.isWifiWizardVisible = true
                    } label: {
                        Label("Connect over Wi-Fi…", systemImage: "wifi")
                    }
                    Button {
                        model.showDiagnostics()
                    } label: {
                        Label("Connection Diagnostics…", systemImage: "stethoscope")
                    }
                }
                Section("Developer Tools") {
                    Button {
                        model.isLogcatVisible = true
                        if !model.isLogcatRunning { model.startLogcat() }
                    } label: {
                        Label("Logcat…", systemImage: "doc.text.magnifyingglass")
                    }
                    .disabled(model.selectedSerial == nil)

                    Button {
                        model.isApkManagerVisible = true
                        if model.packages.isEmpty { model.loadPackages() }
                    } label: {
                        Label("APK Manager…", systemImage: "shippingbox")
                    }
                    .disabled(model.selectedSerial == nil)
                }
                Section("View Options") {
                    Toggle("Show Hidden Files", isOn: $model.showHidden)
                    Toggle("Folders First", isOn: $model.foldersFirst)
                    Picker("Density", selection: $model.density) {
                        ForEach(Density.allCases, id: \.self) { d in
                            Text(d.label).tag(d)
                        }
                    }
                }
                Section {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.currentPath, forType: .string)
                    } label: {
                        Label("Copy Current Path", systemImage: "doc.on.doc")
                    }
                    .disabled(model.selectedSerial == nil)

                    Button {
                        model.isHelpVisible = true
                    } label: {
                        Label("ADB Browser Help", systemImage: "questionmark.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .help("Tools & view options")
        }
    }

    // MARK: - Empty states

    private var adbMissingView: some View {
        EmptyStateView(
            icon: "exclamationmark.triangle",
            title: "adb Not Found",
            message: "Couldn't locate the adb binary. Set its path in Settings (⌘,) — usually ~/Library/Android/sdk/platform-tools/adb.",
            tint: .orange
        ) {
            Button("Try Again") { model.start() }
                .buttonStyle(.borderedProminent)
        }
    }

    private var noDeviceView: some View {
        let blocked = model.devices.first(where: { !$0.isUsable })
        let title: String
        let message: String
        let icon: String
        let tint: Color
        if let blocked, blocked.state == "unauthorized" {
            icon = "lock.iphone"
            title = "Device Unauthorized"
            message = "\(blocked.prettyModel.isEmpty ? blocked.serial : blocked.prettyModel) is waiting for authorization. Unlock your phone and tap Allow on the debugging prompt."
            tint = .orange
        } else if let blocked, blocked.state == "offline" {
            icon = "wifi.exclamationmark"
            title = "Device Offline"
            message = "\(blocked.prettyModel.isEmpty ? blocked.serial : blocked.prettyModel) is offline. Make sure wireless debugging is enabled or reconnect the cable."
            tint = .orange
        } else {
            icon = "iphone.gen3.radiowaves.left.and.right"
            title = "No Device Connected"
            message = "Plug in your Android device with USB debugging enabled, or pair over Wi-Fi."
            tint = model.accent
        }
        return EmptyStateView(
            icon: icon,
            title: title,
            message: message,
            tint: tint
        ) {
            Button("Connect over Wi-Fi…") { model.isWifiWizardVisible = true }
                .buttonStyle(.borderedProminent)
            Button("Refresh") { model.refreshDevices() }
            Button("Diagnostics") { model.showDiagnostics() }
        }
    }

    // MARK: - Sheets

    @ViewBuilder
    private func sheetView(_ mode: SheetMode) -> some View {
        switch mode {
        case .newFolder:
            NameInputSheet(title: "New Folder", initialValue: "", buttonLabel: "Create", accent: model.accent) { name in
                model.makeDirectory(named: name)
            }
        case .rename(let file):
            NameInputSheet(title: "Rename “\(file.name)”", initialValue: file.name, buttonLabel: "Rename", accent: model.accent) { name in
                model.rename(file, to: name)
            }
        }
    }
}

fileprivate extension Color {
    static let amberAccent = Color(red: 1.0, green: 0.72, blue: 0.20)
}

// MARK: - Filter bar compact toggle button

private struct FilterToggleButton: View {
    let icon: String
    let label: String
    let isActive: Bool
    let tint: Color
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.caption.weight(isActive ? .semibold : .medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isActive
                            ? tint.opacity(DS.tonal)
                            : hovering ? Color.primary.opacity(0.06) : Color.clear
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isActive ? tint.opacity(0.28) : Color.clear, lineWidth: 0.75)
            )
            .foregroundStyle(isActive ? tint : Color.secondary)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.14), value: isActive)
    }
}

/// Hosts the transfer flight animation. Observes TransferCenter directly so
/// enqueue pulses fire without re-rendering the whole window.
private struct FlightOverlayHost: View {
    @ObservedObject var transfers: TransferCenter
    let accent: Color

    @State private var flights: [FlightOverlay.Flight] = []

    var body: some View {
        FlightOverlay(flights: flights, accent: accent)
            .onChange(of: transfers.flightTrigger) { _, trigger in
                let flight = FlightOverlay.Flight(id: trigger, isUpload: transfers.flightIsUpload)
                flights.append(flight)
                Task {
                    try? await Task.sleep(for: .seconds(1.0))
                    flights.removeAll { $0.id == flight.id }
                }
            }
    }
}

/// The bottom status bar. Split into its own view so 400 ms transfer-progress
/// ticks re-render only this strip, not the file table above it.
private struct StatusBarView: View {
    @ObservedObject var model: BrowserViewModel
    @ObservedObject var transfers: TransferCenter

    private var selectionSummary: String {
        let totalCount = model.visibleEntries.count
        let itemWord = totalCount == 1 ? "item" : "items"
        let selected = model.selectedFiles
        if selected.isEmpty {
            return "\(totalCount) \(itemWord)"
        }
        let selectedBytes = selected.compactMap { $0.type == .file ? $0.size : nil }.reduce(0, +)
        if selectedBytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: selectedBytes, countStyle: .file)
            return "\(totalCount) \(itemWord) · \(selected.count) selected (\(formatted))"
        }
        return "\(totalCount) \(itemWord) · \(selected.count) selected"
    }

    var body: some View {
        HStack(spacing: 10) {
            if let transfer = transfers.active {
                HStack(spacing: 8) {
                    Image(systemName: transfer.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(model.accent)
                    Text(transfer.name)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 210, alignment: .leading)
                    if let fraction = transfer.fraction {
                        ProgressView(value: fraction)
                            .frame(width: 120)
                            .tint(model.accent)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    if !transfer.speed.isEmpty {
                        Text(transfer.speed)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(model.accent)
                    }
                    if let counter = transfer.counter {
                        Text(counter)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        model.cancelCurrentTransfer()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel this transfer")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule(style: .continuous).fill(model.accent.opacity(DS.tonalFaint)))
                .overlay(Capsule(style: .continuous).strokeBorder(model.accent.opacity(0.20), lineWidth: 0.75))

                if transfers.queuedCount > 0 {
                    Button {
                        model.isTransferDrawerVisible = true
                    } label: {
                        Label("+\(transfers.queuedCount) queued", systemImage: "tray.full")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Show transfer queue")
                }
            } else if model.isBusy {
                ProgressView().controlSize(.mini)
                Text(model.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !model.statusMessage.isEmpty {
                Text(model.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(selectionSummary)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if transfers.hasAny {
                Button {
                    model.isTransferDrawerVisible = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "tray.full")
                        if transfers.batches.count > 0 {
                            Text("\(transfers.batches.count)")
                                .monospacedDigit()
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("Show transfers")
            }

            if model.selectedSerial != nil {
                HStack(spacing: 4) {
                    Circle()
                        .fill(model.inRootTerritory ? Color.orange : (model.suAvailable ? Color.orange.opacity(0.75) : Color.secondary.opacity(0.5)))
                        .frame(width: 6, height: 6)
                    Image(systemName: model.suAvailable ? "lock.open.fill" : "lock")
                        .font(.system(size: 10, weight: .semibold))
                    Text(model.rootMode.badge)
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous).fill(
                        model.inRootTerritory ? Color.orange.opacity(0.24)
                            : model.suAvailable ? Color.orange.opacity(0.12)
                            : Color.primary.opacity(0.06)
                    )
                )
                .overlay(
                    Capsule(style: .continuous).strokeBorder(
                        model.inRootTerritory ? Color.orange.opacity(0.45) : Color.clear,
                        lineWidth: 0.75
                    )
                )
                .foregroundStyle(model.suAvailable ? Color.orange : Color.secondary)
                .help(model.inRootTerritory
                      ? "Superuser territory — this path is invisible to a plain adb shell"
                      : "How file operations are executed on the device")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

struct NameInputSheet: View {
    let title: String
    let initialValue: String
    let buttonLabel: String
    var accent: Color = .accentColor
    let onCommit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var text = ""

    private var hasSlash: Bool { text.contains("/") }
    private var canCommit: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && !hasSlash
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                TonalIconBadge(icon: buttonLabel == "Create" ? "folder.badge.plus" : "pencil",
                               tint: accent, side: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(buttonLabel == "Create" ? "Create a folder in the current directory." : "Enter a new name for this item.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                TextField("Name", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .frame(width: 340)
                    .focused($focused)
                    .onSubmit(commit)

                if hasSlash {
                    Text("Names cannot contain “/”.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(buttonLabel, action: commit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCommit)
            }
        }
        .padding(22)
        .tint(accent)
        .onAppear {
            text = initialValue
            focused = true
        }
    }

    private func commit() {
        let name = text.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/") else { return }
        dismiss()
        onCommit(name)
    }
}
