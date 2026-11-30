import SwiftUI

struct GetInfoSheet: View {
    let file: RemoteFile
    @ObservedObject var model: BrowserViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var octal: String
    @State private var owner: String
    @State private var group: String
    @State private var measuredSize: Int64?
    @State private var isMeasuring = false
    @State private var copiedPath = false

    private let originalOctal: String
    private let permsEditable: Bool

    init(file: RemoteFile, model: BrowserViewModel) {
        self.file = file
        self.model = model
        let parsed = Self.octalFromPermissions(file.permissions)
        originalOctal = parsed ?? ""
        permsEditable = parsed != nil
        _octal = State(initialValue: parsed ?? "")
        _owner = State(initialValue: file.owner)
        _group = State(initialValue: file.group)
    }

    var body: some View {
        let tint = file.accentTint(deviceAccent: model.accent)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                TonalIconBadge(icon: file.icon, tint: tint, side: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(kindLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(file.permissions)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(.bar)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("GENERAL")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)

                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 9) {
                        infoRow("Path") {
                            HStack(spacing: 8) {
                                Text(file.path)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(file.path, forType: .string)
                                    copiedPath = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.4))
                                        copiedPath = false
                                    }
                                } label: {
                                    Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(copiedPath ? Color.green : Color.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Copy path")
                            }
                        }

                        infoRow("Size") {
                            if let measured = measuredSize {
                                Text(ByteCountFormatter.string(fromByteCount: measured, countStyle: .file))
                                    .monospacedDigit()
                            } else if file.type == .file {
                                Text(file.sizeText)
                                    .monospacedDigit()
                            } else if isMeasuring {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.mini)
                                    Text("Calculating…").font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                Button("Calculate…") {
                                    isMeasuring = true
                                    Task {
                                        measuredSize = await model.measureSize(of: file)
                                        isMeasuring = false
                                    }
                                }
                                .controlSize(.small)
                            }
                        }

                        infoRow("Modified") {
                            Text(file.modified).monospacedDigit()
                        }

                        if let target = file.linkTarget {
                            infoRow("Links to") {
                                Text(target)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(14)
                .surfaceCard(cornerRadius: DS.cornerLarge)

                VStack(alignment: .leading, spacing: 10) {
                    Text("OWNERSHIP & PERMISSIONS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)

                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
                        infoRow("Owner") {
                            HStack(spacing: 6) {
                                TextField("owner", text: $owner)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 120)
                                Text(":").foregroundStyle(.secondary)
                                TextField("group", text: $group)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 120)
                            }
                        }

                        infoRow("Mode") {
                            if permsEditable {
                                VStack(alignment: .leading, spacing: 8) {
                                    permissionToggles
                                    HStack(spacing: 8) {
                                        Text("Octal")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        TextField("0644", text: $octal)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.system(.callout, design: .monospaced))
                                            .frame(width: 74)
                                    }
                                }
                            } else {
                                Text(file.permissions)
                                    .font(.system(.callout, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(14)
                .surfaceCard(cornerRadius: DS.cornerLarge)
            }
            .padding(18)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply Changes") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasChanges)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .frame(width: 470)
        .tint(model.accent)
    }

    // MARK: pieces

    @ViewBuilder
    private func infoRow(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        GridRow {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            content()
                .font(.callout)
                .gridColumnAlignment(.leading)
        }
    }

    private var permissionToggles: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("")
                Text("Read").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text("Write").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text("Exec").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(Array(["Owner", "Group", "Other"].enumerated()), id: \.offset) { triad, label in
                GridRow {
                    Text(label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    ForEach(0..<3, id: \.self) { bit in
                        Toggle("", isOn: bitBinding(triad: triad, bit: bit))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                    }
                }
            }
        }
    }

    /// Toggles read/write the low three octal digits; a special-bits digit
    /// (setuid/setgid/sticky) in front is preserved untouched.
    private func bitBinding(triad: Int, bit: Int) -> Binding<Bool> {
        Binding(
            get: {
                let digits = lowDigits()
                guard digits.count == 3 else { return false }
                let value = digits[triad]
                return value & (4 >> bit) != 0
            },
            set: { on in
                var digits = lowDigits()
                guard digits.count == 3 else { return }
                if on { digits[triad] |= (4 >> bit) } else { digits[triad] &= ~(4 >> bit) }
                let prefix = octal.count == 4 ? String(octal.first!) : ""
                octal = prefix + digits.map(String.init).joined()
            }
        )
    }

    private func lowDigits() -> [Int] {
        let low = octal.suffix(3)
        guard low.count == 3 else { return [] }
        return low.compactMap { $0.wholeNumberValue }
    }

    private var hasChanges: Bool {
        let trimmedOctal = octal.trimmingCharacters(in: .whitespacesAndNewlines)
        let octalChanged = permsEditable && trimmedOctal != originalOctal
        if octalChanged && !AdbClient.isValidOctal(trimmedOctal) { return false }

        let trimmedOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        let ownerChanged = trimmedOwner != file.owner || trimmedGroup != file.group
        if ownerChanged && (trimmedOwner.isEmpty || trimmedGroup.isEmpty) { return false }

        return octalChanged || ownerChanged
    }

    private func apply() {
        let trimmedOctal = octal.trimmingCharacters(in: .whitespacesAndNewlines)
        let newOctal = (permsEditable && trimmedOctal != originalOctal && AdbClient.isValidOctal(trimmedOctal))
            ? trimmedOctal : nil
        let trimmedOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        let newOwner = (trimmedOwner != file.owner || trimmedGroup != file.group)
            && !trimmedOwner.isEmpty && !trimmedGroup.isEmpty
            ? "\(trimmedOwner):\(trimmedGroup)" : nil
        guard newOctal != nil || newOwner != nil else { return }
        dismiss()
        model.applyFileInfo(file, octal: newOctal, ownerGroup: newOwner)
    }

    private var kindLabel: String {
        switch file.type {
        case .directory: return "Folder"
        case .file: return "File"
        case .symlink: return "Symbolic link"
        case .blockDevice: return "Block device"
        case .charDevice: return "Character device"
        case .socket: return "Socket"
        case .fifo: return "Named pipe"
        case .unknown: return "Unknown"
        }
    }

    /// "drwxrws--x" → "2771"-style octal (with special-bits digit when set).
    static func octalFromPermissions(_ perms: String) -> String? {
        let chars = Array(perms)
        guard chars.count >= 10 else { return nil }
        var digits = [0, 0, 0]
        var special = 0
        for triad in 0..<3 {
            for bit in 0..<3 {
                let c = chars[1 + triad * 3 + bit]
                if c == "?" { return nil }
                let isSet: Bool
                switch c {
                case "r", "w", "x": isSet = true
                case "s", "t": isSet = true     // executable + special bit
                case "S", "T": isSet = false    // special bit only
                default: isSet = false
                }
                if isSet { digits[triad] |= (4 >> bit) }
                if bit == 2 {
                    if triad == 0 && (c == "s" || c == "S") { special |= 4 }
                    if triad == 1 && (c == "s" || c == "S") { special |= 2 }
                    if triad == 2 && (c == "t" || c == "T") { special |= 1 }
                }
            }
        }
        let low = digits.map(String.init).joined()
        return special > 0 ? "\(special)\(low)" : low
    }
}
