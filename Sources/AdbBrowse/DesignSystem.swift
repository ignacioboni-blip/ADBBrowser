import SwiftUI

// MARK: - Design tokens
//
// Cohesive macOS-native visual system with subtle Material You accent harmony:
// refined corner radii, crisp hairline borders, layered tonal surfaces, and
// semantic file-type tints so every view feels calm, legible, and modern.

enum DS {
    /// Corner radius scale.
    static let cornerSmall: CGFloat = 7
    static let corner: CGFloat = 10
    static let cornerLarge: CGFloat = 14
    static let cornerXL: CGFloat = 20

    /// Standard tonal-container opacities over system surfaces.
    static let tonalFaint: Double = 0.06
    static let tonal: Double = 0.13
    static let tonalStrong: Double = 0.21

    /// Subtle hairline border over light & dark system backgrounds.
    static let hairline = Color.primary.opacity(0.08)
    static let surfaceFill = Color(nsColor: .controlBackgroundColor).opacity(0.65)
}

// MARK: - Semantic file-type styling

extension RemoteFile {
    /// Harmonious icon tint for each file category.
    func accentTint(deviceAccent: Color) -> Color {
        switch type {
        case .directory:
            return deviceAccent
        case .symlink:
            return .teal
        case .blockDevice, .charDevice:
            return .orange
        case .socket, .fifo:
            return .purple
        case .unknown:
            return .secondary
        case .file:
            let ext = (name as NSString).pathExtension.lowercased()
            switch ext {
            case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp":
                return .blue
            case "mp4", "mkv", "mov", "avi", "webm":
                return .purple
            case "mp3", "ogg", "flac", "wav", "m4a", "opus":
                return .pink
            case "apk", "apex":
                return .green
            case "zip", "tar", "gz", "7z", "rar", "xz", "zst":
                return .orange
            case "pdf":
                return .red
            case "db", "sqlite":
                return .indigo
            case "txt", "log", "md", "json", "xml", "prop", "conf", "rc", "sh":
                return .cyan
            default:
                return .secondary
            }
        }
    }

    /// Short uppercase extension tag for gallery badges (e.g. "APK", "PDF").
    var shortExtensionBadge: String? {
        guard type == .file else { return nil }
        let ext = (name as NSString).pathExtension.uppercased()
        guard !ext.isEmpty, ext.count <= 5 else { return nil }
        return ext
    }
}

// MARK: - Surface card modifier

struct SurfaceCardModifier: ViewModifier {
    var cornerRadius: CGFloat = DS.cornerLarge
    var tint: Color? = nil

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tint.map { AnyShapeStyle($0.opacity(DS.tonalFaint)) }
                          ?? AnyShapeStyle(DS.surfaceFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        tint.map { $0.opacity(0.20) } ?? DS.hairline,
                        lineWidth: 1
                    )
            )
    }
}

extension View {
    func surfaceCard(cornerRadius: CGFloat = DS.cornerLarge, tint: Color? = nil) -> some View {
        modifier(SurfaceCardModifier(cornerRadius: cornerRadius, tint: tint))
    }
}

// MARK: - Tonal icon badge

/// A rounded-square icon container with a soft gradient wash and hairline ring.
struct TonalIconBadge: View {
    let icon: String
    let tint: Color
    var side: CGFloat = 34

    var body: some View {
        let radius = side * 0.30
        Image(systemName: icon)
            .font(.system(size: side * 0.45, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(DS.tonalStrong), tint.opacity(DS.tonal * 0.8)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(tint.opacity(0.22), lineWidth: 0.75)
            )
    }
}

// MARK: - Sheet header

/// Unified chrome for tool sheets: tonal icon badge, title/subtitle, actions.
struct SheetHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    let icon: String
    let tint: Color
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TonalIconBadge(icon: icon, tint: tint, side: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack(spacing: 8) { actions() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(.bar)
            Divider()
        }
    }
}

// MARK: - Search pill

/// Refined capsule search/filter field with active tint highlight.
struct SearchPillField<Trailing: View>: View {
    let icon: String
    let placeholder: String
    @Binding var text: String
    let tint: Color
    var focused: FocusState<Bool>.Binding?
    var onExit: (() -> Void)?
    @ViewBuilder var trailing: () -> Trailing

    init(icon: String = "magnifyingglass",
         placeholder: String,
         text: Binding<String>,
         tint: Color,
         focused: FocusState<Bool>.Binding? = nil,
         onExit: (() -> Void)? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.icon = icon
        self.placeholder = placeholder
        self._text = text
        self.tint = tint
        self.focused = focused
        self.onExit = onExit
        self.trailing = trailing
    }

    private var isActive: Bool {
        !text.isEmpty || (focused?.wrappedValue ?? false)
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isActive ? tint : Color.secondary)
            field
            trailing()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .font(.callout)
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(isActive ? 0.9 : 0.55))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    isActive ? tint.opacity(0.55) : DS.hairline,
                    lineWidth: isActive ? 1.25 : 1
                )
        )
        .animation(.easeOut(duration: 0.16), value: isActive)
        .animation(.easeOut(duration: 0.14), value: text.isEmpty)
    }

    @ViewBuilder
    private var field: some View {
        let base = TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
        if let focused {
            base
                .focused(focused)
                .onExitCommand { onExit?() }
        } else {
            base
                .onExitCommand { onExit?() }
        }
    }
}

// MARK: - Keycap hint

/// Small keyboard-shortcut / hint chip ("↩", "⌘K", "ESC").
struct KeycapHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }
}

// MARK: - Subtle inline callout banner

struct CalloutBanner: View {
    let icon: String
    let message: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: DS.corner, style: .continuous)
                .fill(tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.corner, style: .continuous)
                .strokeBorder(tint.opacity(0.24), lineWidth: 1)
        )
    }
}

// MARK: - Empty state

/// Expressive empty state: layered tonal halo, clear hierarchy, actions.
struct EmptyStateView<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    let tint: Color
    @ViewBuilder var actions: () -> Actions

    init(icon: String, title: String, message: String, tint: Color,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.icon = icon
        self.title = title
        self.message = message
        self.tint = tint
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(0.18), tint.opacity(0.02), .clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: 56
                        )
                    )
                    .frame(width: 112, height: 112)
                Image(systemName: icon)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 76, height: 76)
                    .background(
                        Circle()
                            .fill(tint.opacity(DS.tonal))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(tint.opacity(0.22), lineWidth: 1)
                    )
            }
            .padding(.bottom, 12)

            Text(title)
                .font(.title2.weight(.semibold))
                .padding(.bottom, 6)

            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .padding(.bottom, 20)

            HStack(spacing: 10) { actions() }
                .controlSize(.large)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
