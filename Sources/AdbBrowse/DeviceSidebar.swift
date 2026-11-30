import SwiftUI

struct DeviceSidebarView: View {
    @ObservedObject var model: BrowserViewModel

    var body: some View {
        List {
            Section {
                deviceCard
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 8, trailing: 6))
                    .listRowBackground(Color.clear)
            }

            Section("Places") {
                ForEach(BrowserViewModel.places, id: \.path) { place in
                    SidebarNavRow(
                        title: place.name,
                        icon: place.icon,
                        isSelected: model.currentPath == place.path,
                        accent: model.accent
                    ) {
                        model.navigate(to: place.path)
                    }
                    .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                    .listRowBackground(Color.clear)
                }
            }

            if !model.bookmarks.isEmpty {
                Section("Favorites") {
                    ForEach(model.bookmarks) { bookmark in
                        SidebarNavRow(
                            title: bookmark.name,
                            icon: "star.fill",
                            iconTint: .yellow,
                            isSelected: model.currentPath == bookmark.path,
                            accent: model.accent
                        ) {
                            model.navigate(to: bookmark.path)
                        }
                        .contextMenu {
                            Button("Rename Favorite…") { model.renameBookmark(bookmark) }
                            Button("Remove Favorite") { model.removeBookmark(bookmark.path) }
                            Divider()
                            Button("Copy Path") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(bookmark.path, forType: .string)
                            }
                        }
                        .help(bookmark.path)
                        .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                        .listRowBackground(Color.clear)
                    }
                }
            }

            Section("Tools") {
                SidebarNavRow(
                    title: "Connect over Wi-Fi",
                    icon: "wifi",
                    iconTint: .blue,
                    isSelected: false,
                    accent: model.accent
                ) {
                    model.isWifiWizardVisible = true
                }
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowBackground(Color.clear)

                SidebarNavRow(
                    title: "Logcat",
                    icon: "doc.text.magnifyingglass",
                    iconTint: .purple,
                    isSelected: false,
                    accent: model.accent,
                    disabled: model.selectedSerial == nil
                ) {
                    model.isLogcatVisible = true
                    if !model.isLogcatRunning { model.startLogcat() }
                }
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowBackground(Color.clear)

                SidebarNavRow(
                    title: "APK Manager",
                    icon: "shippingbox",
                    iconTint: .green,
                    isSelected: false,
                    accent: model.accent,
                    disabled: model.selectedSerial == nil
                ) {
                    model.isApkManagerVisible = true
                    if model.packages.isEmpty { model.loadPackages() }
                }
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowBackground(Color.clear)

                SidebarNavRow(
                    title: "Diagnostics",
                    icon: "stethoscope",
                    iconTint: .teal,
                    isSelected: false,
                    accent: model.accent
                ) {
                    model.showDiagnostics()
                }
                .listRowInsets(EdgeInsets(top: 1.5, leading: 6, bottom: 1.5, trailing: 6))
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Live device card

    private var selectedDevice: DeviceInfo? {
        model.devices.first(where: { $0.serial == model.selectedSerial })
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: selectedDevice == nil ? "iphone.slash" : "iphone.gen3")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(selectedDevice == nil ? Color.secondary : model.accent)
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selectedDevice == nil
                                      ? Color.secondary.opacity(0.10)
                                      : model.accent.opacity(DS.tonalStrong))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    selectedDevice == nil ? DS.hairline : model.accent.opacity(0.26),
                                    lineWidth: 0.75
                                )
                        )

                    if let device = selectedDevice {
                        Circle()
                            .fill(device.isUsable ? Color.green : Color.orange)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                            .offset(x: 2, y: 2)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    if let device = selectedDevice {
                        Text(device.prettyModel.isEmpty ? device.serial : device.prettyModel)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: 4) {
                            Image(systemName: device.transportIcon)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(device.isWireless ? Color.blue : Color.green)
                            Text(device.isWireless ? "Wi-Fi ADB" : "USB ADB")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No Device")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Plug in or pair Wi-Fi")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 0)

                if let level = model.deviceStatus.batteryLevel {
                    batteryBadge(level: level, isCharging: model.deviceStatus.isCharging)
                }
            }

            if let used = model.deviceStatus.usedFraction, let text = model.deviceStatus.storageText {
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                            Capsule(style: .continuous)
                                .fill(storageTint(for: used))
                                .frame(width: max(6, geo.size.width * used))
                        }
                    }
                    .frame(height: 5)
                    .animation(.easeOut(duration: 0.4), value: used)

                    HStack(spacing: 4) {
                        Text(text)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text("\(Int((used * 100).rounded()))% used")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            if selectedDevice != nil {
                HStack(spacing: 6) {
                    if model.rootMode != .unknown {
                        HStack(spacing: 4) {
                            Image(systemName: model.suAvailable ? "lock.open.fill" : "lock")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(model.rootMode.badge)
                                .font(.caption2.weight(.semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(model.suAvailable ? Color.orange.opacity(0.16) : Color.primary.opacity(0.06))
                        )
                        .foregroundStyle(model.suAvailable ? Color.orange : Color.secondary)
                    }

                    Spacer(minLength: 0)

                    if let theme = model.theme {
                        HStack(spacing: 4) {
                            ForEach(Array(theme.stops.enumerated()), id: \.offset) { _, stop in
                                Circle()
                                    .fill(stop)
                                    .frame(width: 9, height: 9)
                                    .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                            }
                        }
                        .help("Material You palette from the phone's wallpaper")
                    }
                }
            } else {
                Button {
                    model.isWifiWizardVisible = true
                } label: {
                    Label("Pair over Wi-Fi…", systemImage: "wifi")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                .fill(cardGradient)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                .strokeBorder(
                    selectedDevice == nil ? DS.hairline : model.accent.opacity(0.20),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
    }

    private func batteryBadge(level: Int, isCharging: Bool) -> some View {
        let tint: Color = isCharging ? .green : (level <= 15 ? .red : .secondary)
        return HStack(spacing: 3) {
            Image(systemName: isCharging ? "bolt.fill" : model.deviceStatus.batteryIcon)
                .font(.system(size: 10, weight: .semibold))
            Text("\(level)%")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isCharging ? Color.green.opacity(0.14) : Color.primary.opacity(0.06))
        )
        .fixedSize()
        .help(isCharging ? "Charging (\(level)%)" : "Battery \(level)%")
    }

    private func storageTint(for used: Double) -> Color {
        if used >= 0.92 { return .red }
        if used >= 0.82 { return .orange }
        return model.accent
    }

    /// Subtle wallpaper-derived wash; falls back to a calm neutral surface.
    private var cardGradient: AnyShapeStyle {
        if let theme = model.theme, theme.stops.count >= 2 {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [
                        theme.stops[0].opacity(0.18),
                        theme.stops[theme.stops.count - 1].opacity(0.08),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        if selectedDevice != nil {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [model.accent.opacity(0.12), model.accent.opacity(0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        return AnyShapeStyle(DS.surfaceFill)
    }
}

// MARK: - Sidebar navigation row

private struct SidebarNavRow: View {
    let title: String
    let icon: String
    var iconTint: Color? = nil
    let isSelected: Bool
    let accent: Color
    var disabled: Bool = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? accent : (iconTint ?? Color.secondary))
                    .frame(width: 18, alignment: .center)
                Text(title)
                    .font(.callout)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? accent : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(DS.tonalStrong)
                            : hovering ? Color.primary.opacity(0.06) : Color.clear
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }
}

// MARK: - Breadcrumb path bar

struct BreadcrumbBar: View {
    @ObservedObject var model: BrowserViewModel
    @FocusState private var pathFocused: Bool

    var body: some View {
        if model.isEditingPath {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.caption)
                    .foregroundStyle(model.accent)
                TextField("Path", text: $model.pathFieldText)
                    .textFieldStyle(.plain)
                    .font(.system(.callout, design: .monospaced))
                    .focused($pathFocused)
                    .onSubmit { model.navigate(to: model.pathFieldText) }
                    .onExitCommand {
                        model.pathFieldText = model.currentPath
                        model.isEditingPath = false
                    }
                    .onAppear { pathFocused = true }
                Button {
                    model.pathFieldText = model.currentPath
                    model.isEditingPath = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(minWidth: 280, idealWidth: 420)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(model.accent.opacity(0.6), lineWidth: 1.25)
            )
        } else {
            HStack(spacing: 1) {
                let segments = model.pathSegments
                let visible = segments.count > 4 ? Array(segments.suffix(4)) : segments

                if segments.count > 4 {
                    Menu {
                        ForEach(segments.dropLast(4)) { seg in
                            Button(seg.name == "/" ? "Device root /" : seg.name) {
                                model.navigate(to: seg.path)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    chevron
                }

                ForEach(Array(visible.enumerated()), id: \.element.id) { i, seg in
                    if i > 0 { chevron }
                    crumb(seg, isLast: seg.path == model.currentPath)
                }

                Button {
                    model.pathFieldText = model.currentPath
                    model.isEditingPath = true
                } label: {
                    Image(systemName: "character.cursor.ibeam")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .help("Edit path (⇧⌘G)")
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(DS.hairline, lineWidth: 0.75)
            )
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func crumb(_ seg: PathSegment, isLast: Bool) -> some View {
        CrumbButton(segment: seg, isLast: isLast, accent: model.accent) {
            model.navigate(to: seg.path)
        }
    }
}

private struct CrumbButton: View {
    let segment: PathSegment
    let isLast: Bool
    let accent: Color
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if segment.name == "/" {
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 11.5, weight: .semibold))
                } else {
                    Text(segment.name)
                        .lineLimit(1)
                }
            }
            .font(.callout)
            .fontWeight(isLast ? .semibold : .regular)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(isLast ? accent : (hovering ? accent.opacity(0.16) : Color.clear))
            )
            .foregroundStyle(isLast ? accent.contrastingText : (hovering ? accent : Color.secondary))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(isLast ? "Current folder — \(segment.path)" : "Go to \(segment.path)")
    }
}
