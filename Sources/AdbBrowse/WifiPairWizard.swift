import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

enum QRGenerator {
    static func image(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let ci = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let rep = NSCIImageRep(ciImage: ci)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

struct WifiPairWizard: View {
    @ObservedObject var model: BrowserViewModel
    @Environment(\.dismiss) private var dismiss

    enum Step: Int, CaseIterable {
        case prepare, pair, connect, done
    }
    enum PairMode: Hashable { case code, qr }

    @State private var step: Step = .prepare
    @State private var pairMode: PairMode = .qr
    @State private var pairEndpoint = ""
    @State private var pairCode = ""
    @State private var connectEndpoint = ""
    @State private var connectedTo = ""
    @State private var busy = false
    @State private var isScanningConnect = false
    @State private var errorText: String?
    @State private var discoveredPairingEndpoint: String?
    @State private var discoveredConnectHost: String?
    @State private var pairedHost: String?
    @State private var skippedPairing = false
    @State private var alreadyPaired: MdnsService?
    @State private var qr: QrPairing?
    @State private var qrImage: NSImage?
    @State private var qrWaiting = false
    @State private var qrAttempt = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, minHeight: 260, alignment: .topLeading)
                .padding(22)
            Divider()
            footer
        }
        .frame(width: 490)
        .tint(model.accent)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            TonalIconBadge(icon: "wifi", tint: model.accent, side: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect over Wi-Fi")
                    .font(.title3.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 5) {
                ForEach(Step.allCases, id: \.rawValue) { s in
                    Capsule(style: .continuous)
                        .fill(s.rawValue <= step.rawValue ? model.accent : Color.primary.opacity(0.12))
                        .frame(width: s == step ? 22 : 7, height: 7)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: step)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    private var subtitle: String {
        switch step {
        case .prepare: return "Step 1 of 3 · Prepare your Android device"
        case .pair: return "Step 2 of 3 · Pair with your Mac"
        case .connect: return "Step 3 of 3 · Establish connection"
        case .done: return "Wireless debugging ready"
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch step {
        case .prepare: prepareStep
        case .pair: pairStep
        case .connect: connectStep
        case .done: doneStep
        }
    }

    private var prepareStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keep your Mac and phone on the same Wi-Fi network, then on your phone:")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                instruction(1, "Open Settings ▸ Developer options ▸ Wireless debugging and turn it on.")
                instruction(2, "Tap “Pair device with QR code” (or “…with pairing code”).")
                instruction(3, "On the next screen, scan the QR code or enter the pairing address and code.")
            }
            .padding(14)
            .surfaceCard(cornerRadius: DS.cornerLarge)

            if let svc = alreadyPaired {
                HStack(alignment: .center, spacing: 12) {
                    TonalIconBadge(icon: "checkmark.seal.fill", tint: model.accent, side: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Device found at \(svc.endpoint)")
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("Already paired with this Mac? Connect right away.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Button("Connect") {
                        skippedPairing = true
                        pairedHost = svc.host
                        connectEndpoint = svc.endpoint
                        advanceTo(.connect)
                        doConnect()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(12)
                .surfaceCard(cornerRadius: DS.cornerLarge, tint: model.accent)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: alreadyPaired != nil)
        .task { await scanForAlreadyPaired() }
    }

    /// Pairing survives on Android — if the phone is already broadcasting a
    /// connect service, the user shouldn't be forced through pairing again.
    private func scanForAlreadyPaired() async {
        await model.ensureWirelessReady()
        for attempt in 0..<3 {
            guard !Task.isCancelled, step == .prepare else { return }
            let services = await model.mdnsScan()
            if let svc = services.first(where: { $0.isConnect }) {
                alreadyPaired = svc
                return
            }
            if attempt < 2 {
                try? await Task.sleep(for: .milliseconds(900))
            }
        }
    }

    private var pairTaskID: String {
        "\(pairMode)-\(qrAttempt)"
    }

    private var pairStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("", selection: $pairMode) {
                Label("QR Code", systemImage: "qrcode").tag(PairMode.qr)
                Label("Pairing Code", systemImage: "number").tag(PairMode.code)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if pairMode == .qr {
                qrPairContent
            } else {
                codePairContent
            }
            errorBanner
        }
        .task(id: pairTaskID) {
            if pairMode == .qr {
                await runQrFlow()
            } else {
                await pollPairingMdns()
            }
        }
    }

    private var codePairContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter the IP address, port, and 6-digit code shown in the “Pair with pairing code” dialog on your phone.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                field("IP address & port", text: $pairEndpoint, placeholder: "192.168.1.50:37123", mono: true)
                field("Pairing code", text: $pairCode, placeholder: "123456", mono: true)
            }
            .padding(14)
            .surfaceCard(cornerRadius: DS.cornerLarge)

            if let endpoint = discoveredPairingEndpoint {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(model.accent)
                    Text("Detected pairing service at \(endpoint)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if pairEndpoint.trimmingCharacters(in: .whitespacesAndNewlines) != endpoint {
                        Button("Use") { pairEndpoint = endpoint }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .surfaceCard(cornerRadius: DS.corner, tint: model.accent)
            } else if let host = discoveredConnectHost {
                Label("Found a device on the network at \(host)", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var qrPairContent: some View {
        VStack(spacing: 14) {
            Text("On your phone, tap “Pair device with QR code” and point the camera at this code.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 12) {
                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 176, height: 176)
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.cornerLarge, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
                } else {
                    ProgressView()
                        .frame(width: 200, height: 200)
                }

                if errorText != nil && !qrWaiting {
                    Button {
                        qr = nil
                        qrImage = nil
                        errorText = nil
                        qrAttempt &+= 1
                    } label: {
                        Label("Generate New QR Code", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(model.accent)
                            .symbolEffect(.pulse, isActive: qrWaiting)
                        Text(qrWaiting ? "Waiting for your phone to scan…" : "Preparing pairing session…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule(style: .continuous).fill(model.accent.opacity(DS.tonalFaint)))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity)
    }

    private var connectStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(skippedPairing
                 ? "Enter the IP address & port shown on the main Wireless debugging screen on your phone."
                 : "Pairing succeeded! Enter the IP address & port from the main Wireless debugging screen (the port usually differs from the pairing port).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                field("IP address & port", text: $connectEndpoint, placeholder: "192.168.1.50:41234", mono: true)
                if isScanningConnect && !isValid(connectEndpoint) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Looking for your device via mDNS…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .surfaceCard(cornerRadius: DS.cornerLarge)

            errorBanner
        }
        .task {
            if !skippedPairing {
                await prefillConnect()
            }
        }
    }

    private var doneStep: some View {
        VStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [model.accent.opacity(0.22), .clear],
                            center: .center,
                            startRadius: 10,
                            endRadius: 54
                        )
                    )
                    .frame(width: 108, height: 108)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(model.accent)
            }
            VStack(spacing: 5) {
                Text("Connected Wirelessly")
                    .font(.title3.weight(.semibold))
                Text("\(connectedTo) is ready. You can unplug the USB cable.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if step == .pair || step == .connect {
                Button("Back") { back() }.disabled(busy)
            }
            Spacer()
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            primaryButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch step {
        case .prepare:
            Button("Continue") {
                skippedPairing = false
                advanceTo(.pair)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        case .pair:
            if pairMode == .code {
                Button(busy ? "Pairing…" : "Pair") { doPair() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !isValid(pairEndpoint) || pairCode.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)
                    .overlay { if busy { ProgressView().controlSize(.small) } }
            }
        case .connect:
            Button(busy ? "Connecting…" : "Connect") { doConnect() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(busy || !isValid(connectEndpoint))
                .overlay { if busy { ProgressView().controlSize(.small) } }
        case .done:
            Button("Done") { close() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Actions

    private func advanceTo(_ s: Step) {
        errorText = nil
        withAnimation(.easeInOut(duration: 0.2)) { step = s }
    }

    private func back() {
        errorText = nil
        skippedPairing = false
        withAnimation(.easeInOut(duration: 0.2)) {
            step = step == .connect ? .pair : .prepare
        }
    }

    /// Generate a QR and watch mDNS until the phone scans it, then pair.
    private func runQrFlow() async {
        guard step == .pair, pairMode == .qr else { return }
        errorText = nil
        if qr == nil {
            let newQr = model.makeQrPairing()
            qr = newQr
            qrImage = QRGenerator.image(from: newQr.payload)
        }
        guard let qr else { return }
        qrWaiting = true
        defer { qrWaiting = false }
        do {
            let pairedEndpoint = try await model.qrPairAndWait(qr)
            pairedHost = EndpointAddress.hostOnly(from: pairedEndpoint)
            skippedPairing = false
            advanceTo(.connect)
        } catch is CancellationError {
            // mode switched or wizard closed — leave quietly
        } catch {
            errorText = (error as? AdbError)?.message ?? error.localizedDescription
        }
    }

    /// Continuously poll mDNS while in manual pairing-code mode so the pairing
    /// endpoint appears as soon as the user opens the dialog on their phone.
    private func pollPairingMdns() async {
        await model.ensureWirelessReady()
        while !Task.isCancelled && step == .pair && pairMode == .code {
            let services = await model.mdnsScan()
            guard !Task.isCancelled, step == .pair, pairMode == .code else { return }
            if let pairing = services.first(where: { $0.isPairing }) {
                discoveredPairingEndpoint = pairing.endpoint
                if pairEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pairEndpoint = pairing.endpoint
                }
            } else if let connect = services.first(where: { $0.isConnect }) {
                discoveredConnectHost = connect.host
            }
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }

    private func doPair() {
        busy = true
        errorText = nil
        let endpoint = pairEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                await model.ensureWirelessReady()
                try await model.wifiPair(endpoint: endpoint, code: code)
                pairedHost = EndpointAddress.hostOnly(from: endpoint)
                skippedPairing = false
                busy = false
                advanceTo(.connect)
            } catch {
                busy = false
                errorText = (error as? AdbError)?.message ?? error.localizedDescription
            }
        }
    }

    private func doConnect() {
        busy = true
        errorText = nil
        let endpoint = connectEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let serial = try await model.wifiConnect(endpoint: endpoint)
                connectedTo = serial
                busy = false
                withAnimation(.easeInOut(duration: 0.2)) { step = .done }
            } catch {
                busy = false
                errorText = (error as? AdbError)?.message ?? error.localizedDescription
            }
        }
    }

    /// After pairing, poll mDNS for a few seconds to auto-fill the connect
    /// endpoint without blocking manual entry.
    private func prefillConnect() async {
        isScanningConnect = true
        defer { isScanningConnect = false }

        for attempt in 0..<8 {
            guard !Task.isCancelled, step == .connect else { return }
            let services = await model.mdnsScan().filter(\.isConnect)
            guard !Task.isCancelled, step == .connect else { return }

            let chosen: MdnsService?
            if let preferredHost = pairedHost,
               let match = services.first(where: { $0.host == preferredHost }) {
                chosen = match
            } else if services.count == 1 || pairedHost == nil {
                chosen = services.first
            } else {
                chosen = nil
            }

            if let chosen {
                if !isValid(connectEndpoint) {
                    connectEndpoint = chosen.endpoint
                }
                return
            }

            if attempt == 0, connectEndpoint.isEmpty, let preferredHost = pairedHost {
                let displayHost = preferredHost.contains(":") ? "[\(preferredHost)]" : preferredHost
                connectEndpoint = displayHost + ":"
            }

            if attempt < 7 {
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func close() {
        model.isWifiWizardVisible = false
        dismiss()
    }

    // MARK: - Pieces

    private func instruction(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .foregroundStyle(model.accent.contrastingText)
                .frame(width: 21, height: 21)
                .background(Circle().fill(model.accent))
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String, mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .font(mono ? .system(.body, design: .monospaced) : .body)
                .autocorrectionDisabled()
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let errorText {
            CalloutBanner(icon: "exclamationmark.triangle.fill", message: errorText, tint: .red)
        }
    }

    private func isValid(_ endpoint: String) -> Bool {
        EndpointAddress.parse(endpoint) != nil
    }
}
