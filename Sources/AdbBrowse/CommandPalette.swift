import SwiftUI

struct PaletteItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    var subtitle: String?
    var hint: String?
    let action: () -> Void
}

struct CommandPaletteView: View {
    @ObservedObject var model: BrowserViewModel
    var onNewFolder: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var hoveredIndex: Int?
    @State private var searchResults: [String]?
    @State private var isSearching = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let items = buildItems()
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: searchResults != nil ? "doc.text.magnifyingglass" : "sparkle.magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(model.accent)
                TextField("Go to folder, find files, or run a command…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .onSubmit { activate(items, at: selectedIndex) }
                    .onKeyPress(.downArrow) {
                        selectedIndex = min(selectedIndex + 1, max(0, items.count - 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        selectedIndex = max(selectedIndex - 1, 0)
                        return .handled
                    }
                    .onExitCommand { close() }

                if isSearching {
                    ProgressView().controlSize(.small)
                } else if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                KeycapHint(text: "ESC")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            row(item, isSelected: i == selectedIndex, isHovered: hoveredIndex == i)
                                .id(i)
                                .onHover { over in
                                    hoveredIndex = over ? i : (hoveredIndex == i ? nil : hoveredIndex)
                                }
                                .onTapGesture { activate(items, at: i) }
                        }
                        if items.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.title2)
                                    .foregroundStyle(.tertiary)
                                Text("No matches")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 380)
                .onChange(of: selectedIndex) { _, new in
                    proxy.scrollTo(new, anchor: nil)
                }
            }

            Divider()

            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    KeycapHint(text: "↑↓")
                    Text("Navigate")
                }
                HStack(spacing: 5) {
                    KeycapHint(text: "↩")
                    Text("Open")
                }
                if query.isEmpty {
                    HStack(spacing: 5) {
                        KeycapHint(text: "/")
                        Text("Jump to path")
                    }
                }
                Spacer()
                Text("\(items.count) results")
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.025))
        }
        .frame(width: 600)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.cornerXL, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.cornerXL, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.32), radius: 36, y: 14)
        .onAppear { fieldFocused = true }
        .onChange(of: query) {
            selectedIndex = 0
            hoveredIndex = nil
            searchResults = nil
        }
    }

    private func row(_ item: PaletteItem, isSelected: Bool, isHovered: Bool) -> some View {
        HStack(spacing: 11) {
            Image(systemName: item.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isSelected ? model.accent : Color.secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? model.accent.opacity(DS.tonalStrong) : Color.primary.opacity(0.06))
                )
            VStack(alignment: .leading, spacing: 1.5) {
                Text(item.title)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            if let hint = item.hint {
                KeycapHint(text: hint)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: DS.corner, style: .continuous)
                .fill(
                    isSelected
                        ? model.accent.opacity(DS.tonal)
                        : isHovered ? Color.primary.opacity(0.05) : Color.clear
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.corner, style: .continuous)
                .strokeBorder(isSelected ? model.accent.opacity(0.28) : Color.clear, lineWidth: 0.75)
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.corner, style: .continuous))
    }

    // MARK: - Item construction

    private func buildItems() -> [PaletteItem] {
        if let results = searchResults {
            return results.map { path in
                PaletteItem(
                    id: "find:\(path)", icon: "doc.text.magnifyingglass",
                    title: (path as NSString).lastPathComponent, subtitle: path, hint: "jump"
                ) {
                    model.revealSearchResult(path)
                    close()
                }
            }
        }

        var fixed: [PaletteItem] = []
        if query.hasPrefix("/") {
            fixed.append(PaletteItem(id: "goto", icon: "arrow.right.circle", title: "Go to \(query)", hint: "↩") {
                model.navigate(to: query)
                close()
            })
        }

        let actions: [PaletteItem] = [
            PaletteItem(id: "act:newfolder", icon: "folder.badge.plus", title: "New Folder…") {
                close(); onNewFolder()
            },
            PaletteItem(id: "act:upload", icon: "square.and.arrow.up", title: "Upload Files Here…") {
                close(); model.uploadViaPanel()
            },
            PaletteItem(id: "act:download", icon: "square.and.arrow.down", title: "Download Selection to Mac…") {
                close(); model.download(model.selectedFiles)
            },
            PaletteItem(id: "act:hidden", icon: "eye", title: "Toggle Hidden Files", hint: "⇧⌘.") {
                model.showHidden.toggle(); close()
            },
            PaletteItem(id: "act:reload", icon: "arrow.clockwise", title: "Reload", hint: "⌘R") {
                model.reload(); close()
            },
            PaletteItem(id: "act:bookmark", icon: "star", title: "Bookmark This Folder") {
                model.addBookmarkForCurrentPath(); close()
            },
            PaletteItem(id: "act:wifi", icon: "wifi", title: "Connect over Wi-Fi…", hint: "⇧⌘W") {
                model.isWifiWizardVisible = true; close()
            },
            PaletteItem(id: "act:diagnostics", icon: "stethoscope", title: "Connection Diagnostics…", hint: "⇧⌘D") {
                model.showDiagnostics(); close()
            },
            PaletteItem(id: "act:logcat", icon: "doc.text.magnifyingglass", title: "Logcat…", hint: "⇧⌘L") {
                model.isLogcatVisible = true
                if !model.isLogcatRunning { model.startLogcat() }
                close()
            },
            PaletteItem(id: "act:apkmanager", icon: "shippingbox", title: "APK Manager…", hint: "⇧⌘P") {
                model.isApkManagerVisible = true
                if model.packages.isEmpty { model.loadPackages() }
                close()
            },
        ]

        let places = BrowserViewModel.places.map { place in
            PaletteItem(id: "place:\(place.path)", icon: place.icon, title: place.name, subtitle: place.path) {
                model.navigate(to: place.path)
                close()
            }
        }

        let recents = model.recentPaths
            .filter { path in
                path != model.currentPath && !BrowserViewModel.places.contains(where: { $0.path == path })
            }
            .prefix(6)
            .map { path in
                PaletteItem(id: "recent:\(path)", icon: "clock", title: (path as NSString).lastPathComponent,
                            subtitle: path) {
                    model.navigate(to: path)
                    close()
                }
            }

        let entries = model.visibleEntries.map { file in
            PaletteItem(id: "entry:\(file.id)", icon: file.icon, title: file.name,
                        hint: file.isNavigable ? "open" : "select") {
                if file.isNavigable {
                    model.activate(file)
                } else {
                    model.selection = [file.id]
                }
                close()
            }
        }

        if query.isEmpty {
            return fixed + Array(recents) + places + actions
        }

        var candidates: [PaletteItem] = actions
        candidates.append(contentsOf: places)
        candidates.append(contentsOf: recents)
        candidates.append(contentsOf: entries)

        var scored: [(score: Int, item: PaletteItem)] = []
        for item in candidates {
            let score = Self.fuzzyScore(query, item.title)
            if score > 0 { scored.append((score, item)) }
        }
        scored.sort { $0.score > $1.score }

        var out: [PaletteItem] = fixed
        out.append(contentsOf: scored.prefix(11).map(\.item))
        if query.count >= 2 {
            out.append(PaletteItem(
                id: "act:search", icon: "magnifyingglass",
                title: "Search device for “\(query)”",
                subtitle: "find under \(model.currentPath)", hint: "↩"
            ) { runDeviceSearch() })
        }
        return out
    }

    private func activate(_ items: [PaletteItem], at index: Int) {
        guard items.indices.contains(index) else { return }
        items[index].action()
    }

    private func runDeviceSearch() {
        guard !isSearching else { return }
        isSearching = true
        let q = query
        Task {
            let results = await model.searchDevice(q)
            guard q == query else { return }
            searchResults = results
            isSearching = false
            selectedIndex = 0
        }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.15)) {
            model.isPaletteVisible = false
        }
    }

    /// Subsequence match with streak and prefix bonuses.
    static func fuzzyScore(_ needle: String, _ haystack: String) -> Int {
        let n = Array(needle.lowercased())
        let h = Array(haystack.lowercased())
        guard !n.isEmpty else { return 1 }
        var score = 0, ni = 0, streak = 0
        for ch in h {
            if ni < n.count && ch == n[ni] {
                ni += 1
                streak += 1
                score += 1 + streak
            } else {
                streak = 0
            }
        }
        guard ni == n.count else { return 0 }
        if h.starts(with: n) { score += 20 }
        return score
    }
}
