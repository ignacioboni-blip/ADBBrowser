import SwiftUI

/// Icon or photo thumbnail for a remote file; loads lazily via the store.
struct FileThumbView: View {
    let file: RemoteFile
    @ObservedObject var model: BrowserViewModel
    let side: CGFloat

    @State private var image: NSImage?

    var body: some View {
        let tint = file.accentTint(deviceAccent: model.accent)
        let corner = max(4, side * 0.14)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                    )
                    .transition(.opacity.animation(.easeOut(duration: 0.18)))
            } else {
                Image(systemName: file.icon)
                    .font(.system(size: side * 0.54, weight: file.isDirectory ? .semibold : .medium))
                    .foregroundStyle(tint)
                    .frame(width: side, height: side)
            }
        }
        .task(id: file.id) {
            if image == nil, ThumbnailStore.canThumbnail(file) {
                image = await model.thumbnail(for: file)
            }
        }
    }
}

struct FileGridView: View {
    @ObservedObject var model: BrowserViewModel
    var contextMenuBuilder: ([RemoteFile]) -> AnyView

    private var compact: Bool { model.density == .compact }
    private var thumbSide: CGFloat { compact ? 66 : 92 }
    private var gridSpacing: CGFloat { compact ? 10 : 14 }

    var body: some View {
        if model.visibleEntries.isEmpty {
            emptyFolderView
                .contextMenu { contextMenuBuilder([]) }
        } else {
            let columns = [GridItem(.adaptive(minimum: compact ? 92 : 124, maximum: compact ? 124 : 162),
                                    spacing: gridSpacing)]
            ScrollView {
                LazyVGrid(columns: columns, spacing: gridSpacing) {
                    ForEach(model.visibleEntries) { file in
                        cell(file)
                            .contextMenu {
                                let target = model.selection.contains(file.id) ? model.selectedFiles : [file]
                                contextMenuBuilder(target)
                            }
                    }
                }
                .padding(compact ? 12 : 18)
            }
            .contextMenu { contextMenuBuilder([]) }
        }
    }

    @ViewBuilder
    private var emptyFolderView: some View {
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
                message: "Drop files here from Finder or upload them from your Mac.",
                tint: model.accent
            ) {
                Button("Upload Files…") { model.uploadViaPanel() }
                    .buttonStyle(.borderedProminent)
                Button("Reload") { model.reload() }
            }
        }
    }

    private func cell(_ file: RemoteFile) -> some View {
        GridCell(file: file, model: model, compact: compact, thumbSide: thumbSide)
    }
}

private struct GridCell: View {
    let file: RemoteFile
    @ObservedObject var model: BrowserViewModel
    let compact: Bool
    let thumbSide: CGFloat

    @State private var hovering = false

    var body: some View {
        let isSelected = model.selection.contains(file.id)
        let tint = file.accentTint(deviceAccent: model.accent)
        let isThumb = ThumbnailStore.canThumbnail(file)

        VStack(spacing: compact ? 5 : 8) {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    if !isThumb {
                        RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.16), tint.opacity(0.06)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                                    .strokeBorder(tint.opacity(0.18), lineWidth: 0.75)
                            )
                    }
                    FileThumbView(file: file, model: model, side: thumbSide)
                }
                .frame(width: thumbSide, height: thumbSide)
                .shadow(color: .black.opacity(hovering || isSelected ? 0.14 : 0.06),
                        radius: hovering || isSelected ? 8 : 4,
                        y: hovering || isSelected ? 4 : 2)

                if !compact, !isThumb, let ext = file.shortExtensionBadge {
                    Text(ext)
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(.regularMaterial)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(tint.opacity(0.25), lineWidth: 0.5)
                        )
                        .padding(5)
                }
            }
            .scaleEffect(hovering && !isSelected ? 1.025 : 1)

            VStack(spacing: 2) {
                Text(file.name)
                    .font(compact ? .caption2 : .caption)
                    .fontWeight(isSelected ? .semibold : .medium)
                    .lineLimit(compact ? 1 : 2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                    .foregroundStyle(isSelected ? model.accent : Color.primary)

                if !compact {
                    Text(file.isDirectory ? "Folder" : (file.linkTarget != nil ? "Link" : file.sizeText))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(compact ? 6 : 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: DS.cornerLarge + 2, style: .continuous)
                .fill(isSelected
                      ? model.accent.opacity(DS.tonal)
                      : hovering ? Color.primary.opacity(0.045) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.cornerLarge + 2, style: .continuous)
                .strokeBorder(
                    isSelected ? model.accent.opacity(0.6)
                        : hovering ? DS.hairline : Color.clear,
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.cornerLarge + 2, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: hovering)
        .animation(.easeOut(duration: 0.14), value: isSelected)
        .draggable(file)
        .gesture(TapGesture(count: 2).onEnded { model.activate(file) })
        .simultaneousGesture(TapGesture().onEnded {
            if NSEvent.modifierFlags.contains(.command) {
                if model.selection.contains(file.id) {
                    model.selection.remove(file.id)
                } else {
                    model.selection.insert(file.id)
                }
            } else {
                model.selection = [file.id]
            }
        })
    }
}
