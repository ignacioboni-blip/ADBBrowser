import CryptoKit
import Darwin
import Foundation

struct ShellResult {
    let stdout: String
    let stderr: String
    let exitCode: Int32

    var ok: Bool { exitCode == 0 }
    var combinedError: String {
        let e = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !e.isEmpty { return e }
        return stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

/// Thin async wrapper around the adb binary. All methods are safe to call
/// from any task; shell commands reuse per-device persistent shells while
/// transfers and control commands spawn short-lived processes.
final class AdbClient: Sendable {
    let adbPath: String

    init(adbPath: String) {
        self.adbPath = adbPath
    }

    // MARK: adb binary discovery

    static func resolveAdbPath() -> String? {
        if let custom = UserDefaults.standard.string(forKey: "adbPath")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: expanded) {
                return expanded
            }
        }
        var candidates = [
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/opt/homebrew/share/android-commandlinetools/platform-tools/adb",
            "/usr/local/share/android-commandlinetools/platform-tools/adb",
        ]
        if let sdkRoot = ProcessInfo.processInfo.environment["ANDROID_SDK_ROOT"], !sdkRoot.isEmpty {
            candidates.insert(sdkRoot + "/platform-tools/adb", at: 0)
        }
        if let home = ProcessInfo.processInfo.environment["ANDROID_HOME"], !home.isEmpty {
            candidates.insert(home + "/platform-tools/adb", at: 0)
        }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func resolveAapt2Path() -> String? {
        var roots: [String] = []
        if let home = ProcessInfo.processInfo.environment["ANDROID_HOME"], !home.isEmpty {
            roots.append(home + "/build-tools")
        }
        if let sdkRoot = ProcessInfo.processInfo.environment["ANDROID_SDK_ROOT"], !sdkRoot.isEmpty {
            roots.append(sdkRoot + "/build-tools")
        }
        roots.append(NSHomeDirectory() + "/Library/Android/sdk/build-tools")
        roots.append("/opt/homebrew/share/android-commandlinetools/build-tools")
        roots.append("/usr/local/share/android-commandlinetools/build-tools")

        for root in roots {
            guard let versions = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for version in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                let candidate = root + "/" + version + "/aapt2"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: low-level process runner

    /// Environment for every adb process we spawn. `ADB_MDNS_OPENSCREEN=0`
    /// forces adb's server to use Apple's Bonjour mDNS backend; the bundled
    /// "openscreen" backend is broken for `adb pair` on macOS (it faults with
    /// "protocol fault (couldn't read status message)" before any network I/O).
    static let serverEnvironment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        env["ADB_MDNS_OPENSCREEN"] = "0"
        env["ADB_MDNS"] = "1"
        return env
    }()

    /// Start the adb server once, up front. Without this, the app's concurrent
    /// startup calls each try to fork-start a server and collide on port 5037
    /// ("Address already in use" / "server didn't ACK").
    func startServer() async {
        _ = try? await run(["start-server"], timeout: 30)
    }

    /// Restart the adb server so it picks up `serverEnvironment` (needed when a
    /// server started by something else — with the broken backend — is running).
    func restartServer() async {
        await shellPool.invalidateAll()
        _ = try? await run(["kill-server"], timeout: 10)
        _ = try? await run(["start-server"], timeout: 20)
    }

    func shutdown() async {
        await shellPool.invalidateAll()
    }

    func invalidateShells(for serial: String) async {
        await shellPool.invalidate(serial: serial)
    }

    fileprivate struct RawResult {
        let stdout: Data
        let stderr: Data
        let exitCode: Int32
    }

    private func run(_ arguments: [String], timeout: TimeInterval) async throws -> ShellResult {
        let raw = try await runRaw(arguments, timeout: timeout)
        return ShellResult(
            stdout: String(decoding: raw.stdout, as: UTF8.self),
            stderr: String(decoding: raw.stderr, as: UTF8.self),
            exitCode: raw.exitCode
        )
    }

    private func runRaw(_ arguments: [String], timeout: TimeInterval) async throws -> RawResult {
        try await Self.runProcess(
            executable: adbPath,
            arguments: arguments,
            environment: AdbClient.serverEnvironment,
            timeout: timeout,
            timeoutMessage: "adb command timed out: adb \(arguments.joined(separator: " "))"
        )
    }

    private static func runLocal(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> ShellResult {
        let raw = try await runLocalRaw(executable, arguments, timeout: timeout)
        return ShellResult(
            stdout: String(decoding: raw.stdout, as: UTF8.self),
            stderr: String(decoding: raw.stderr, as: UTF8.self),
            exitCode: raw.exitCode
        )
    }

    private static func runLocalRaw(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> RawResult {
        try await runProcess(
            executable: executable,
            arguments: arguments,
            environment: nil,
            timeout: timeout,
            timeoutMessage: "\(executable) timed out"
        )
    }

    /// Non-blocking Process runner using `readabilityHandler` + `terminationHandler`
    /// (zero blocked GCD threads per invocation), cancellable timeout work item,
    /// and SIGTERM -> SIGKILL escalation.
    private static func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        timeout: TimeInterval,
        timeoutMessage: String
    ) async throws -> RawResult {
        let state = ProcessRunState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if state.begin(continuation: continuation) == false {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if let environment {
                    process.environment = environment
                }

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let outHandle = outPipe.fileHandleForReading
                let errHandle = errPipe.fileHandleForReading

                let timeoutWork = DispatchWorkItem {
                    state.timeout(message: timeoutMessage)
                }

                outHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        try? handle.close()
                        state.finishStdout()
                    } else {
                        state.appendStdout(data)
                    }
                }

                errHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        try? handle.close()
                        state.finishStderr()
                    } else {
                        state.appendStderr(data)
                    }
                }

                process.terminationHandler = { proc in
                    state.markTerminated(status: proc.terminationStatus)
                }

                do {
                    try process.run()
                } catch {
                    outHandle.readabilityHandler = nil
                    errHandle.readabilityHandler = nil
                    try? outHandle.close()
                    try? errHandle.close()
                    state.failLaunch(message: "Could not launch \(executable): \(error.localizedDescription)")
                    return
                }

                if state.attach(process: process, outHandle: outHandle, errHandle: errHandle, timeoutWork: timeoutWork) {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    // MARK: shell helpers

    /// Quote a string for the device-side shell.
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private let shellPool = ShellPool()

    /// Run a shell command on the device via a persistent `adb shell`
    /// (root shell when `su`), falling back to a one-shot invocation only if
    /// the persistent shell transport itself dies (device reconnect, su death).
    /// Slow commands must pass `lane: .bulk` so they never block navigation.
    func shell(_ command: String, serial: String, su: Bool, timeout: TimeInterval = 25,
               lane: ShellLane = .interactive) async throws -> ShellResult {
        let persistent = await shellPool.shell(adbPath: adbPath, serial: serial, su: su, lane: lane)
        do {
            return try await persistent.run(command, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch is ShellTransportError {
            try Task.checkCancellation()
            return try await oneShotShell(command, serial: serial, su: su, timeout: timeout)
        } catch {
            throw error
        }
    }

    /// Spawn a fresh adb process for one command. Slower, but has no shared
    /// state — used as fallback and for root-mode probes.
    func oneShotShell(_ command: String, serial: String, su: Bool, timeout: TimeInterval = 25) async throws -> ShellResult {
        let full = su ? "su -c \(Self.quote(command))" : command
        return try await run(["-s", serial, "shell", "-T", full], timeout: timeout)
    }

    // MARK: devices & root

    /// Raw (un-deduplicated) `adb devices -l` entries. Needed by wireless
    /// auto-reconnect so it sees every active transport without being fooled by
    /// UI deduplication.
    func listRawDevices() async throws -> [DeviceInfo] {
        let result = try await run(["devices", "-l"], timeout: 15)
        guard result.ok else { throw AdbError(message: "adb devices failed: \(result.combinedError)") }

        var devices: [DeviceInfo] = []
        for rawLine in result.stdout.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty
                || line.hasPrefix("*")
                || line.lowercased().hasPrefix("list of devices") {
                continue
            }
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard tokens.count >= 2 else { continue }
            let serial = tokens[0]
            let state = tokens[1]
            var model = "", codename = "", product = ""
            for t in tokens.dropFirst(2) {
                if t.hasPrefix("model:") { model = String(t.dropFirst(6)) }
                else if t.hasPrefix("device:") { codename = String(t.dropFirst(7)) }
                else if t.hasPrefix("product:") { product = String(t.dropFirst(8)) }
            }
            devices.append(DeviceInfo(serial: serial, state: state, model: model,
                                      deviceCodename: codename, product: product))
        }
        return devices
    }

    func listDevices() async throws -> [DeviceInfo] {
        DeviceInfo.deduplicated(try await listRawDevices())
    }

    /// Detect how we can get root without restarting adbd. Uses one-shot
    /// shells so a hung `su` prompt can't poison the persistent shell.
    func detectRootMode(serial: String) async -> RootMode {
        if let r = try? await oneShotShell("id -u", serial: serial, su: false, timeout: 15),
           r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0" {
            return .adbdRoot
        }
        // Generous timeout: first run may pop a Magisk/KernelSU grant dialog on the phone.
        if let r = try? await oneShotShell("id -u", serial: serial, su: true, timeout: 45),
           r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0" {
            return .su
        }
        return .none
    }

    // MARK: live device presence

    /// Battery, storage and Material You seed color in one shell round-trip.
    /// Best-effort: any probe that fails just leaves its field nil.
    func fetchStatus(serial: String) async -> DeviceStatus {
        var status = DeviceStatus()

        let script = """
        echo __ADBB_BATT__
        dumpsys battery 2>/dev/null
        echo __ADBB_DF__
        df -kP /data 2>/dev/null || df -k /data 2>/dev/null || df -k /sdcard 2>/dev/null
        echo __ADBB_THEME__
        settings get secure theme_customization_overlay_packages 2>/dev/null
        """
        guard let r = try? await shell(script, serial: serial, su: false, timeout: 15, lane: .bulk) else {
            return status
        }

        enum Section { case none, batt, df, theme }
        var section: Section = .none
        var dfLines: [String] = []
        var themeLines: [String] = []

        for rawLine in r.stdout.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .init(charactersIn: "\r"))
            switch line {
            case "__ADBB_BATT__": section = .batt; continue
            case "__ADBB_DF__": section = .df; continue
            case "__ADBB_THEME__": section = .theme; continue
            default: break
            }

            switch section {
            case .none:
                break
            case .batt:
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("level:"), let v = Int(t.dropFirst(6).trimmingCharacters(in: .whitespaces)) {
                    status.batteryLevel = v
                }
                if t == "AC powered: true"
                    || t == "USB powered: true"
                    || t == "Wireless powered: true"
                    || t == "Dock powered: true" {
                    status.isCharging = true
                }
            case .df:
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    dfLines.append(line)
                }
            case .theme:
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    themeLines.append(line)
                }
            }
        }

        // Parse `df -k` output from the bottom up, handling both single-line
        // (`fs total used avail pct mount`) and wrapped continuation lines
        // (`total used avail pct mount`).
        for line in dfLines.reversed() {
            let tok = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if tok.count >= 5, let totalKB = Int64(tok[1]), let availKB = Int64(tok[3]) {
                status.totalBytes = totalKB * 1024
                status.freeBytes = availKB * 1024
                break
            } else if tok.count >= 4, let totalKB = Int64(tok[0]), let availKB = Int64(tok[2]) {
                status.totalBytes = totalKB * 1024
                status.freeBytes = availKB * 1024
                break
            }
        }

        let themeRaw = themeLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = themeRaw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            status.seedHex = (obj["android.theme.customization.system_palette"] as? String)
                ?? (obj["android.theme.customization.accent_color"] as? String)
            status.seedSource = obj["android.theme.customization.color_source"] as? String
        }

        return status
    }

    func wallpaperSignature(serial: String, suAvailable: Bool) async -> String? {
        let command = "stat -c '%Y:%s' /data/system/users/0/wallpaper 2>/dev/null"
        if suAvailable,
           let r = try? await oneShotShell(command, serial: serial, su: true, timeout: 10),
           r.ok {
            let sig = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sig.isEmpty { return sig }
        }
        if let r = try? await oneShotShell(command, serial: serial, su: false, timeout: 10), r.ok {
            let sig = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sig.isEmpty { return sig }
        }
        return nil
    }

    func pullWallpaper(to dir: URL, serial: String, suAvailable: Bool) async throws -> URL {
        try await pull(remotePath: "/data/system/users/0/wallpaper",
                       fileName: "wallpaper",
                       toLocalDir: dir,
                       serial: serial,
                       suAvailable: suAvailable)
        return dir.appendingPathComponent("wallpaper")
    }

    /// Recursive case-insensitive filename search, capped at 80 results.
    func find(query: String, under root: String, serial: String, su: Bool) async -> [String] {
        // Trailing slash makes toybox `find` follow symlinked roots like `/sdcard`.
        let target = root.hasSuffix("/") ? root : root + "/"
        let cmd = "find \(Self.quote(target)) -iname \(Self.quote("*\(query)*")) 2>/dev/null | head -80"
        guard let r = try? await shell(cmd, serial: serial, su: su, timeout: 60, lane: .bulk) else { return [] }
        return r.stdout
            .split(separator: "\n")
            .map { Self.normalizeDevicePath(String($0).trimmingCharacters(in: .init(charactersIn: "\r"))) }
            .filter { $0.hasPrefix("/") && $0 != root }
    }

    /// Recursive disk usage (`du -a -k -d N`) including files, for the
    /// storage sunburst. Returns (path, bytes) pairs; paths are normalized
    /// without repeated or trailing slashes.
    func diskUsage(path: String, serial: String, su: Bool, depth: Int = 3) async throws -> [(path: String, bytes: Int64)] {
        // Trailing slash so du follows symlinked roots like /sdcard.
        let target = path.hasSuffix("/") ? path : path + "/"
        let cmd = "du -a -k -d \(depth) \(Self.quote(target)) 2>/dev/null"
        let result = try await shell(cmd, serial: serial, su: su, timeout: 180, lane: .bulk)

        var entries: [(String, Int64)] = []
        for line in result.stdout.split(separator: "\n") {
            guard let tab = line.firstIndex(where: { $0 == "\t" || $0 == " " }),
                  let kb = Int64(line[..<tab].trimmingCharacters(in: .whitespaces)) else { continue }
            let rawPath = String(line[line.index(after: tab)...])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: .init(charactersIn: "\r"))
            let normalized = Self.normalizeDevicePath(rawPath)
            entries.append((normalized, kb * 1024))
        }
        if entries.isEmpty {
            throw AdbError(message: "Could not measure \(path): \(result.combinedError)")
        }
        return entries
    }

    /// Collapse repeated slashes (`//` -> `/`) and drop trailing slashes (except `/`).
    private static func normalizeDevicePath(_ raw: String) -> String {
        var p = raw
        while p.contains("//") {
            p = p.replacingOccurrences(of: "//", with: "/")
        }
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    /// Current byte size of a remote file (used for push progress).
    func statSize(path: String, serial: String, su: Bool) async -> Int64? {
        guard let r = try? await shell("stat -c %s \(Self.quote(path)) 2>/dev/null", serial: serial, su: su, timeout: 10, lane: .bulk),
              r.ok else { return nil }
        return Int64(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: directory listing

    func list(path: String, serial: String, su: Bool) async throws -> [RemoteFile] {
        // Trailing slash makes toybox ls follow symlinked directories
        // (e.g. /sdcard -> /storage/self/primary) instead of listing the link.
        let target = path.hasSuffix("/") ? path : path + "/"
        let result = try await shell("ls -lA \(Self.quote(target))", serial: serial, su: su)
        // toybox ls exits non-zero if *any* entry fails to stat, but still prints
        // the rest — only fail if we got nothing back.
        let files = LsParser.parse(output: result.stdout, directory: path)
        if !result.ok && files.isEmpty {
            throw AdbError(message: result.combinedError.isEmpty ? "Could not list \(path)" : result.combinedError)
        }
        return files
    }

    func isDirectory(path: String, serial: String, su: Bool) async -> Bool {
        guard let r = try? await shell("test -d \(Self.quote(path))", serial: serial, su: su) else { return false }
        return r.ok
    }

    // MARK: device-side file operations

    func makeDirectory(path: String, serial: String, su: Bool) async throws {
        try await runOrThrow("mkdir \(Self.quote(path))", serial: serial, su: su)
    }

    func delete(path: String, serial: String, su: Bool) async throws {
        try await runOrThrow("rm -rf \(Self.quote(path))", serial: serial, su: su, timeout: 300, lane: .bulk)
    }

    func move(from: String, to: String, serial: String, su: Bool) async throws {
        try await runOrThrow("mv \(Self.quote(from)) \(Self.quote(to))", serial: serial, su: su, timeout: 600, lane: .bulk)
    }

    func copy(from: String, to: String, serial: String, su: Bool) async throws {
        try await runOrThrow("cp -a \(Self.quote(from)) \(Self.quote(to))", serial: serial, su: su, timeout: 3600, lane: .bulk)
    }

    private func runOrThrow(_ command: String, serial: String, su: Bool, timeout: TimeInterval = 60,
                            lane: ShellLane = .interactive) async throws {
        let r = try await shell(command, serial: serial, su: su, timeout: timeout, lane: lane)
        guard r.ok else { throw AdbError(message: r.combinedError.isEmpty ? "Command failed: \(command)" : r.combinedError) }
    }

    // MARK: wireless pairing / connection

    /// True when the running adb server is using the broken openscreen mDNS
    /// backend or has mDNS disabled — i.e. it was started by something else
    /// (Android Studio, a terminal) without `serverEnvironment`. On openscreen
    /// `adb pair` faults and `adb mdns services` comes back empty, so wireless
    /// devices are never rediscovered after Android rotates the debugging port.
    func serverNeedsMdnsRestart() async -> Bool {
        guard let r = try? await run(["mdns", "check"], timeout: 8) else { return false }
        let out = r.combinedOutput
        return out.localizedCaseInsensitiveContains("openscreen")
            || out.localizedCaseInsensitiveContains("mdns daemon unavailable")
    }

    /// `adb pair HOST:PORT CODE` — pairs with the phone's "Pair with code" dialog.
    func pair(endpoint: String, code: String) async throws {
        let r = try await run(["pair", endpoint, code], timeout: 30)
        let out = (r.stdout + "\n" + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        // Check for "successfully paired" specifically so "* daemon started successfully"
        // cannot trigger a false positive when pairing actually failed.
        let paired = r.ok && out.localizedCaseInsensitiveContains("successfully paired")
        guard paired else {
            let reason = out.split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.hasPrefix("*") }
                .last ?? ""
            throw AdbError(message: reason.isEmpty ? "Pairing failed — check the code and address." : reason)
        }
    }

    /// `adb connect HOST:PORT` — connects to an already-paired device.
    /// Returns true if adb reported "already connected".
    @discardableResult
    func connect(endpoint: String, timeout: TimeInterval = 30) async throws -> Bool {
        let r = try await run(["connect", endpoint], timeout: timeout)
        let combined = (r.stdout + "\n" + r.stderr)
        let lines = combined.split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("*") }
        let relevant = lines.joined(separator: "\n").lowercased()
        let alreadyConnected = relevant.contains("already connected")
        let connected = (relevant.contains("connected to") || alreadyConnected)
            && !relevant.contains("failed to connect")
            && !relevant.contains("cannot connect")
            && !relevant.contains("unable to connect")
        guard connected else {
            let reason = lines.last ?? ""
            throw AdbError(message: reason.isEmpty ? "Could not connect to \(endpoint)." : reason)
        }
        return alreadyConnected
    }

    func disconnect(endpoint: String) async {
        await shellPool.invalidate(serial: endpoint)
        _ = try? await run(["disconnect", endpoint], timeout: 10)
    }

    func diagnostics(knownWirelessEndpoints: [String]) async -> ConnectionDiagnostics {
        async let version = run(["version"], timeout: 8)
        async let mdnsCheck = run(["mdns", "check"], timeout: 8)
        async let devices = run(["devices", "-l"], timeout: 10)
        async let mdns = run(["mdns", "services"], timeout: 12)

        let versionResult = try? await version
        let mdnsCheckResult = try? await mdnsCheck
        let devicesResult = try? await devices
        let mdnsResult = try? await mdns

        return ConnectionDiagnostics(
            adbPath: adbPath,
            adbVersion: versionResult?.combinedOutput ?? "Could not read adb version",
            mdnsCheckOutput: mdnsCheckResult?.combinedOutput ?? "Could not check adb mDNS backend",
            devicesOutput: devicesResult?.combinedOutput ?? "Could not read adb devices",
            mdnsOutput: mdnsResult?.combinedOutput ?? "Could not read adb mDNS services",
            knownWirelessEndpoints: knownWirelessEndpoints,
            generatedAt: Date()
        )
    }

    /// `adb mdns services` — devices advertising wireless debugging on the LAN.
    func mdnsServices() async -> [MdnsService] {
        guard let r = try? await run(["mdns", "services"], timeout: 12), r.ok else { return [] }
        var services: [MdnsService] = []
        for rawLine in r.stdout.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty
                || line.hasPrefix("*")
                || line.lowercased().hasPrefix("list of ") {
                continue
            }
            // Prefer tab-delimited columns so mDNS instance names containing spaces stay intact.
            var cols = line.split(separator: "\t", omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if cols.count < 3 {
                cols = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                    .map(String.init)
                    .filter { !$0.isEmpty }
            }
            guard cols.count >= 3 else { continue }
            let endpoint = cols[cols.count - 1]
            let type = cols[cols.count - 2]
            let name = cols[..<(cols.count - 2)].joined(separator: " ")
            guard EndpointAddress.parse(endpoint) != nil else { continue }
            services.append(MdnsService(name: name, type: type, endpoint: endpoint))
        }
        return services
    }

    // MARK: logcat

    func logcat(serial: String) -> AsyncStream<String> {
        let adbPath = self.adbPath
        return AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: adbPath)
            process.arguments = ["-s", serial, "logcat", "-v", "threadtime", "-T", "1"]
            process.environment = AdbClient.serverEnvironment
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            let readHandle = outPipe.fileHandleForReading
            var buffer = Data()
            readHandle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    try? handle.close()
                    continuation.finish()
                    return
                }
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 10) {
                    var lineData = buffer[..<newline]
                    buffer.removeSubrange(...newline)
                    if lineData.last == 13 { lineData = lineData.dropLast() }
                    let line = String(decoding: lineData, as: UTF8.self)
                    if !line.isEmpty {
                        continuation.yield(line)
                    }
                }
            }
            process.terminationHandler = { _ in continuation.finish() }
            continuation.onTermination = { _ in
                readHandle.readabilityHandler = nil
                try? readHandle.close()
                try? errPipe.fileHandleForReading.close()
                if process.isRunning { process.terminate() }
            }
            do {
                try process.run()
            } catch {
                readHandle.readabilityHandler = nil
                try? readHandle.close()
                try? errPipe.fileHandleForReading.close()
                continuation.finish()
            }
        }
    }

    func clearLogcat(serial: String) async {
        _ = try? await run(["-s", serial, "logcat", "-c"], timeout: 8)
    }

    // MARK: packages

    func listPackages(serial: String, thirdPartyOnly: Bool) async throws -> [AndroidPackage] {
        let flag = thirdPartyOnly ? "-3" : ""
        let command = ["pm", "list", "packages", "-f", flag]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let r = try await oneShotShell(command, serial: serial, su: false, timeout: 45)
        guard r.ok else { throw AdbError(message: r.combinedError.isEmpty ? "Could not list packages" : r.combinedError) }
        return r.stdout
            .split(separator: "\n")
            .compactMap { line -> AndroidPackage? in
                let text = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.hasPrefix("package:"), let eq = text.lastIndex(of: "=") else { return nil }
                let pathStart = text.index(text.startIndex, offsetBy: "package:".count)
                let path = String(text[pathStart..<eq])
                let name = String(text[text.index(after: eq)...])
                guard !name.isEmpty, !path.isEmpty else { return nil }
                return AndroidPackage(name: name, apkPath: path)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Resolved once — walking build-tools directories per package is wasted work.
    static let aapt2Path: String? = resolveAapt2Path()

    private struct CachedPackageMeta: Codable {
        var label: String?
    }

    func enrichPackage(_ package: AndroidPackage, serial: String) async -> AndroidPackage {
        guard let aapt2 = Self.aapt2Path, !Task.isCancelled else { return package }
        // Key the cache by install path: Android gives every app update a new
        // /data/app/~~…/ directory, so an updated app never shows the previous
        // version's label or icon.
        let digest = SHA256.hash(data: Data(package.apkPath.utf8))
            .prefix(6).map { String(format: "%02x", $0) }.joined()
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AdbBrowsePackageMetadata", isDirectory: true)
            .appendingPathComponent("\(package.name)-\(digest)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let metaURL = workDir.appendingPathComponent("meta.json")
        if let cachedIcon = Self.cachedIconURL(in: workDir),
           let metaData = try? Data(contentsOf: metaURL),
           let meta = try? JSONDecoder().decode(CachedPackageMeta.self, from: metaData) {
            var enriched = package
            enriched.label = meta.label
            enriched.iconPath = cachedIcon.lastPathComponent == "icon.none" ? nil : cachedIcon.path
            return enriched
        }

        // Pull APKs into a scratch folder inside workDir and always delete them
        // once metadata + icon are extracted so temp storage doesn't grow by GBs.
        let scratchDir = workDir.appendingPathComponent("tmp-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let apkURL = scratchDir.appendingPathComponent("base.apk")
        let pulled = try? await run(["-s", serial, "pull", package.apkPath, apkURL.path], timeout: 45)
        guard pulled?.ok == true, !Task.isCancelled else { return package }

        var enriched = package
        var declaredIcon: String?
        if let badging = try? await Self.runLocal(aapt2, ["dump", "badging", apkURL.path], timeout: 15),
           badging.ok {
            enriched.label = Self.bestApplicationLabel(from: badging.stdout)
            declaredIcon = Self.bestIconPath(from: badging.stdout)
        }
        guard !Task.isCancelled else { return enriched }

        if let iconURL = await extractIcon(for: package, declaredIcon: declaredIcon,
                                           baseURL: apkURL, scratchDir: scratchDir,
                                           workDir: workDir, serial: serial) {
            enriched.iconPath = iconURL.path
        }

        if !Task.isCancelled,
           let encoded = try? JSONEncoder().encode(CachedPackageMeta(label: enriched.label)) {
            try? encoded.write(to: metaURL, options: .atomic)
        }
        return enriched
    }

    private static func cachedIconURL(in workDir: URL) -> URL? {
        try? FileManager.default.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil)
            .first(where: { $0.lastPathComponent.hasPrefix("icon.") })
    }

    /// Find a raster launcher icon for the package. The badging-declared
    /// bitmap in base.apk is tried first, but Play-installed apps usually
    /// declare adaptive (XML) icons and keep the rasters in a
    /// `split_config.<density>.apk` resource split — so fall back to pulling
    /// density splits and scanning every available APK for the best
    /// launcher-looking bitmap.
    private func extractIcon(for package: AndroidPackage, declaredIcon: String?,
                             baseURL: URL, scratchDir: URL, workDir: URL, serial: String) async -> URL? {
        if let cached = Self.cachedIconURL(in: workDir) {
            return cached.lastPathComponent == "icon.none" ? nil : cached
        }

        var apks = [baseURL]
        if let declaredIcon, let url = await extractEntry(declaredIcon, from: baseURL, workDir: workDir) {
            return url
        }

        // Density splits are small and hold the raster resources.
        for splitPath in await splitApkPaths(package: package.name, serial: serial) {
            guard !Task.isCancelled else { return nil }
            let splitName = (splitPath as NSString).lastPathComponent
            guard splitName != "base.apk", splitName.localizedCaseInsensitiveContains("dpi") else { continue }
            let local = scratchDir.appendingPathComponent(splitName)
            guard (try? await run(["-s", serial, "pull", splitPath, local.path], timeout: 45))?.ok == true else { continue }
            apks.append(local)
            if let declaredIcon, let url = await extractEntry(declaredIcon, from: local, workDir: workDir) {
                return url
            }
        }

        // Last resort: the best-scoring, largest launcher bitmap in any APK.
        var best: (score: Int, size: Int, apk: URL, entry: String)?
        for apk in apks {
            guard !Task.isCancelled else { return nil }
            for entry in await Self.zipEntries(in: apk) {
                let score = Self.iconCandidateScore(entry.name)
                guard score > 0 else { continue }
                if best == nil || (score, entry.size) > (best!.score, best!.size) {
                    best = (score, entry.size, apk, entry.name)
                }
            }
        }
        if let best, let url = await extractEntry(best.entry, from: best.apk, workDir: workDir) {
            return url
        }
        FileManager.default.createFile(atPath: workDir.appendingPathComponent("icon.none").path, contents: nil)
        return nil
    }

    /// All APKs of an installed package (base + splits) via `pm path`.
    private func splitApkPaths(package: String, serial: String) async -> [String] {
        guard let r = try? await oneShotShell("pm path \(Self.quote(package))", serial: serial, su: false, timeout: 15),
              r.ok else { return [] }
        return r.stdout.split(separator: "\n").compactMap { line in
            let text = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.hasPrefix("package:") ? String(text.dropFirst("package:".count)) : nil
        }
    }

    /// Unzip a single member to `workDir/icon.<ext>`; nil unless it's a raster.
    private func extractEntry(_ entry: String, from apk: URL, workDir: URL) async -> URL? {
        let ext = (entry as NSString).pathExtension.lowercased()
        guard ["png", "webp", "jpg", "jpeg"].contains(ext) else { return nil }
        guard let data = try? await Self.runLocalRaw("/usr/bin/unzip", ["-p", apk.path, entry], timeout: 10),
              data.exitCode == 0, !data.stdout.isEmpty else { return nil }
        let dest = workDir.appendingPathComponent("icon.\(ext)")
        try? data.stdout.write(to: dest, options: .atomic)
        return FileManager.default.fileExists(atPath: dest.path) ? dest : nil
    }

    /// `unzip -l` listing as (member name, uncompressed size).
    private static func zipEntries(in apk: URL) async -> [(name: String, size: Int)] {
        guard let r = try? await runLocal("/usr/bin/unzip", ["-l", apk.path], timeout: 10), r.ok else { return [] }
        var entries: [(String, Int)] = []
        for line in r.stdout.split(separator: "\n") {
            let tokens = line.split(separator: " ", omittingEmptySubsequences: true)
            guard tokens.count >= 4, let size = Int(tokens[0]), size > 0 else { continue }
            entries.append((tokens[3...].joined(separator: " "), size))
        }
        return entries
    }

    /// Rank zip members as launcher-icon candidates. Plain ic_launcher beats
    /// the round variant, which beats adaptive foreground layers and generic
    /// mipmap rasters; 0 means not a candidate.
    private static func iconCandidateScore(_ name: String) -> Int {
        let lower = name.lowercased()
        guard lower.hasPrefix("res/"),
              lower.hasSuffix(".png") || lower.hasSuffix(".webp") else { return 0 }
        if lower.contains("ic_launcher") {
            if lower.contains("background") || lower.contains("monochrome") { return 0 }
            if lower.contains("foreground") { return 1 }
            return lower.contains("round") ? 2 : 3
        }
        return lower.contains("mipmap") ? 1 : 0
    }

    private static func badgingValue(prefix: String, in text: String) -> String? {
        for line in text.split(separator: "\n").map(String.init) where line.hasPrefix(prefix) {
            let raw = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return raw.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        }
        return nil
    }

    private static func bestApplicationLabel(from badging: String) -> String? {
        if let defaultLabel = badgingValue(prefix: "application-label:", in: badging) {
            return defaultLabel
        }

        let localized = badging
            .split(separator: "\n")
            .map(String.init)
            .filter { $0.hasPrefix("application-label-") }
            .compactMap { line -> (locale: String, label: String)? in
                guard let colon = line.firstIndex(of: ":") else { return nil }
                let localeStart = line.index(line.startIndex, offsetBy: "application-label-".count)
                let locale = String(line[localeStart..<colon])
                let raw = String(line[line.index(after: colon)...])
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                guard !raw.isEmpty else { return nil }
                return (locale, raw)
            }

        if let english = localized.first(where: { $0.locale.hasPrefix("en") }) {
            return english.label
        }
        if let first = localized.first {
            return first.label
        }
        return badgingValue(prefix: "application: label=", in: badging)
    }

    private static func bestIconPath(from badging: String) -> String? {
        let iconLines = badging
            .split(separator: "\n")
            .map(String.init)
            .filter { $0.hasPrefix("application-icon-") || $0.hasPrefix("application-icon:") }

        let bitmap = iconLines.compactMap { line -> String? in
            guard let value = line.split(separator: ":", maxSplits: 1).last else { return nil }
            let path = String(value).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            let ext = (path as NSString).pathExtension.lowercased()
            return ["png", "webp", "jpg", "jpeg"].contains(ext) ? path : nil
        }
        return bitmap.last
    }

    private static func hasSuccessLine(_ text: String) -> Bool {
        text.split(separator: "\n").contains { line in
            line.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare("Success") == .orderedSame
        }
    }

    func launchPackage(_ package: String, serial: String) async throws {
        let command = "monkey -p \(Self.quote(package)) -c android.intent.category.LAUNCHER 1"
        let r = try await oneShotShell(command, serial: serial, su: false, timeout: 15)
        let combined = r.combinedOutput
        guard r.ok,
              !combined.localizedCaseInsensitiveContains("monkey aborted"),
              !combined.localizedCaseInsensitiveContains("no activities found") else {
            throw AdbError(message: r.combinedError.isEmpty ? "Could not launch \(package)" : r.combinedError)
        }
    }

    func forceStopPackage(_ package: String, serial: String) async throws {
        let r = try await oneShotShell("am force-stop \(Self.quote(package))", serial: serial, su: false, timeout: 10)
        guard r.ok else { throw AdbError(message: r.combinedError.isEmpty ? "Could not force-stop \(package)" : r.combinedError) }
    }

    func clearPackageData(_ package: String, serial: String) async throws {
        let r = try await oneShotShell("pm clear \(Self.quote(package))", serial: serial, su: false, timeout: 25)
        guard r.ok, Self.hasSuccessLine(r.stdout) else {
            throw AdbError(message: r.combinedError.isEmpty ? "Could not clear \(package)" : r.combinedError)
        }
    }

    func uninstallPackage(_ package: String, serial: String) async throws {
        let r = try await run(["-s", serial, "uninstall", package], timeout: 60)
        guard r.ok, Self.hasSuccessLine(r.stdout) else {
            throw AdbError(message: r.combinedError.isEmpty ? "Could not uninstall \(package)" : r.combinedError)
        }
    }

    // MARK: APK install

    /// `adb install -r` — installs (or updates) an app from a local APK.
    func installApk(at url: URL, serial: String) async throws {
        let r = try await run(["-s", serial, "install", "-r", url.path], timeout: 600)
        let output = (r.stdout + "\n" + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.ok, Self.hasSuccessLine(output) else {
            // adb prints the useful reason on the last non-empty line,
            // e.g. INSTALL_FAILED_VERSION_DOWNGRADE.
            let reason = output.split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.hasPrefix("*") }
                .last ?? "install failed"
            throw AdbError(message: reason)
        }
    }

    // MARK: file metadata (Get Info)

    static func isValidOctal(_ octal: String) -> Bool {
        let chars = Array(octal)
        guard chars.count == 3 || chars.count == 4 else { return false }
        return chars.allSatisfy { $0 >= "0" && $0 <= "7" }
    }

    func chmod(_ octal: String, path: String, serial: String, su: Bool) async throws {
        let trimmed = octal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidOctal(trimmed) else {
            throw AdbError(message: "Invalid octal permissions: \(octal)")
        }
        try await runOrThrow("chmod \(Self.quote(trimmed)) \(Self.quote(path))", serial: serial, su: su)
    }

    func chown(_ ownerGroup: String, path: String, serial: String, su: Bool) async throws {
        let trimmed = ownerGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ":" else {
            throw AdbError(message: "Invalid owner/group")
        }
        try await runOrThrow("chown \(Self.quote(trimmed)) \(Self.quote(path))", serial: serial, su: su)
    }

    /// Total size of a file or folder tree (`du -sk`), handling both files and
    /// symlinked directories cleanly.
    func sizeOf(path: String, serial: String, su: Bool) async -> Int64? {
        let q = Self.quote(path)
        let cmd = "if [ -d \(q) ]; then du -sk \(Self.quote(path.hasSuffix("/") ? path : path + "/")) 2>/dev/null; else du -sk \(q) 2>/dev/null; fi"
        guard let r = try? await shell(cmd, serial: serial, su: su, timeout: 300, lane: .bulk) else { return nil }
        for rawLine in r.stdout.split(separator: "\n").reversed() {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let sep = line.firstIndex(where: { $0 == "\t" || $0 == " " }),
                  let kb = Int64(line[..<sep]) else { continue }
            return kb * 1024
        }
        return nil
    }

    // MARK: device hot-plug tracking

    /// Long-lived `adb track-devices`: yields whenever the device list
    /// changes, finishes when the tracker dies (caller restarts it).
    func deviceEvents() -> AsyncStream<Void> {
        let adbPath = self.adbPath
        return AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: adbPath)
            process.arguments = ["track-devices"]
            process.environment = AdbClient.serverEnvironment
            let pipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errPipe

            let readHandle = pipe.fileHandleForReading
            readHandle.readabilityHandler = { handle in
                if handle.availableData.isEmpty {
                    handle.readabilityHandler = nil
                    try? handle.close()
                    continuation.finish()
                } else {
                    continuation.yield(())
                }
            }
            process.terminationHandler = { _ in continuation.finish() }
            continuation.onTermination = { _ in
                readHandle.readabilityHandler = nil
                try? readHandle.close()
                try? errPipe.fileHandleForReading.close()
                if process.isRunning { process.terminate() }
            }
            do {
                try process.run()
            } catch {
                readHandle.readabilityHandler = nil
                try? readHandle.close()
                try? errPipe.fileHandleForReading.close()
                continuation.finish()
            }
        }
    }

    // MARK: pull / push (with su staging fallback)

    private func cleanupRemoteStage(_ stage: String, serial: String) {
        // Run in an uncancelled detached task so cancelling a transfer still
        // removes temporary copies from /data/local/tmp on the phone.
        let q = Self.quote(stage)
        Task.detached(priority: .utility) {
            _ = try? await self.shell("rm -rf \(q)", serial: serial, su: true, timeout: 30, lane: .bulk)
        }
    }

    /// Pull `remotePath` to `localDir/destName`. If adbd can't read the
    /// path (su-only root), stage a copy in /data/local/tmp first.
    func pull(remotePath: String, fileName: String, destName: String? = nil,
              toLocalDir localDir: URL, serial: String, suAvailable: Bool) async throws {
        let target = localDir.appendingPathComponent(destName ?? fileName).path
        let direct = try await run(["-s", serial, "pull", remotePath, target], timeout: 3600)
        if direct.ok { return }
        try Task.checkCancellation()
        guard suAvailable else {
            throw AdbError(message: "Pull failed: \(direct.combinedError)")
        }

        let stage = "/data/local/tmp/.adbbrowse-\(UUID().uuidString.prefix(8))"
        let q = Self.quote
        // Stage under the remote file's own basename; dereference a top-level
        // symlink via `readlink -f` so root-only symlink targets pull cleanly.
        let stagedName = (remotePath as NSString).lastPathComponent
        let stagedPath = stage + "/" + stagedName
        do {
            let stageCmd = """
            mkdir -p \(q(stage)) && \
            __src=$(readlink -f \(q(remotePath)) 2>/dev/null || printf '%s' \(q(remotePath))) && \
            cp -a "$__src" \(q(stagedPath)) && \
            chmod -R a+rX \(q(stage))
            """
            try await runOrThrow(stageCmd, serial: serial, su: true, timeout: 3600, lane: .bulk)
            let staged = try await run(["-s", serial, "pull", stagedPath, target], timeout: 3600)
            guard staged.ok else { throw AdbError(message: "Pull failed: \(staged.combinedError)") }
        } catch {
            cleanupRemoteStage(stage, serial: serial)
            throw error
        }
        cleanupRemoteStage(stage, serial: serial)
    }

    /// Push a local file/folder to `remoteDir/destName`. If adbd can't write
    /// there (su-only root), push to /data/local/tmp and `su mv` (falling back
    /// to cross-filesystem `cp -a && rm -rf`) into place.
    func push(localURL: URL, toRemoteDir remoteDir: String, destName: String? = nil,
              serial: String, suAvailable: Bool) async throws {
        let name = destName ?? localURL.lastPathComponent
        let dest = remoteDir == "/" ? "/" + name : remoteDir + "/" + name

        let direct = try await run(["-s", serial, "push", localURL.path, dest], timeout: 3600)
        if direct.ok { return }
        try Task.checkCancellation()
        guard suAvailable else {
            throw AdbError(message: "Push failed: \(direct.combinedError)")
        }

        let stage = "/data/local/tmp/.adbbrowse-\(UUID().uuidString.prefix(8))"
        let q = Self.quote
        do {
            let staged = try await run(["-s", serial, "push", localURL.path, stage], timeout: 3600)
            guard staged.ok else { throw AdbError(message: "Push failed: \(staged.combinedError)") }
            let moveCmd = "mv \(q(stage)) \(q(dest)) 2>/dev/null || (cp -a \(q(stage)) \(q(dest)) && rm -rf \(q(stage)))"
            try await runOrThrow(moveCmd, serial: serial, su: true, timeout: 600, lane: .bulk)
        } catch {
            cleanupRemoteStage(stage, serial: serial)
            throw error
        }
    }
}

/// Synchronized state machine for a single non-blocking `Process` run.
/// Guarantees the continuation is resumed exactly once, cancels the timeout
/// work item promptly on exit, and escalates SIGTERM -> SIGKILL on hang.
private final class ProcessRunState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AdbClient.RawResult, Error>?
    private var process: Process?
    private var outHandle: FileHandle?
    private var errHandle: FileHandle?
    private var timeoutWork: DispatchWorkItem?
    private var drainWork: DispatchWorkItem?

    private var stdoutData = Data()
    private var stderrData = Data()
    private var stdoutDone = false
    private var stderrDone = false
    private var terminated = false
    private var exitCode: Int32 = -1
    private var cancelled = false
    private var resumed = false

    func begin(continuation: CheckedContinuation<AdbClient.RawResult, Error>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled {
            resumed = true
            return false
        }
        self.continuation = continuation
        return true
    }

    func attach(process: Process, outHandle: FileHandle, errHandle: FileHandle, timeoutWork: DispatchWorkItem) -> Bool {
        lock.lock()
        self.process = process
        self.outHandle = outHandle
        self.errHandle = errHandle
        self.timeoutWork = timeoutWork
        let alreadyCancelled = cancelled
        lock.unlock()

        if alreadyCancelled {
            terminateAndFinish(error: CancellationError())
            return false
        }
        return true
    }

    func failLaunch(message: String) {
        let cont: CheckedContinuation<AdbClient.RawResult, Error>?
        lock.lock()
        guard !resumed else { lock.unlock(); return }
        resumed = true
        cont = continuation
        continuation = nil
        timeoutWork?.cancel()
        timeoutWork = nil
        lock.unlock()
        cont?.resume(throwing: AdbError(message: message))
    }

    func appendStdout(_ data: Data) {
        lock.lock()
        stdoutData.append(data)
        lock.unlock()
    }

    func appendStderr(_ data: Data) {
        lock.lock()
        stderrData.append(data)
        lock.unlock()
    }

    func finishStdout() {
        lock.lock()
        stdoutDone = true
        let completion = readyCompletionLocked()
        lock.unlock()
        completion?()
    }

    func finishStderr() {
        lock.lock()
        stderrDone = true
        let completion = readyCompletionLocked()
        lock.unlock()
        completion?()
    }

    func markTerminated(status: Int32) {
        lock.lock()
        terminated = true
        exitCode = status
        timeoutWork?.cancel()
        timeoutWork = nil
        if let completion = readyCompletionLocked() {
            lock.unlock()
            completion()
            return
        }
        // Safety net: if a detached child process (e.g. adb fork-server) kept
        // a pipe FD open after our direct child exited, don't hang forever.
        if !resumed && drainWork == nil {
            let work = DispatchWorkItem { [weak self] in
                self?.forceFinishAfterExit()
            }
            drainWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0, execute: work)
        }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let hasProcess = process != nil
        let earlyCont: CheckedContinuation<AdbClient.RawResult, Error>?
        if !hasProcess && !resumed {
            resumed = true
            earlyCont = continuation
            continuation = nil
        } else {
            earlyCont = nil
        }
        lock.unlock()

        if let earlyCont {
            earlyCont.resume(throwing: CancellationError())
        } else if hasProcess {
            terminateAndFinish(error: CancellationError())
        }
    }

    func timeout(message: String) {
        terminateAndFinish(error: AdbError(message: message))
    }

    private func forceFinishAfterExit() {
        let cont: CheckedContinuation<AdbClient.RawResult, Error>?
        let result: AdbClient.RawResult
        let outH: FileHandle?
        let errH: FileHandle?
        lock.lock()
        guard !resumed else { lock.unlock(); return }
        resumed = true
        cont = continuation
        continuation = nil
        outH = outHandle
        errH = errHandle
        outHandle = nil
        errHandle = nil
        drainWork = nil
        result = AdbClient.RawResult(stdout: stdoutData, stderr: stderrData, exitCode: exitCode)
        lock.unlock()

        outH?.readabilityHandler = nil
        errH?.readabilityHandler = nil
        try? outH?.close()
        try? errH?.close()
        cont?.resume(returning: result)
    }

    private func terminateAndFinish(error: Error) {
        let cont: CheckedContinuation<AdbClient.RawResult, Error>?
        let proc: Process?
        let outH: FileHandle?
        let errH: FileHandle?
        lock.lock()
        if !resumed {
            resumed = true
            cont = continuation
            continuation = nil
        } else {
            cont = nil
        }
        proc = process
        process = nil
        outH = outHandle
        errH = errHandle
        outHandle = nil
        errHandle = nil
        timeoutWork?.cancel()
        timeoutWork = nil
        drainWork?.cancel()
        drainWork = nil
        lock.unlock()

        outH?.readabilityHandler = nil
        errH?.readabilityHandler = nil
        try? outH?.close()
        try? errH?.close()

        if let proc, proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                if proc.isRunning, pid > 0 {
                    Darwin.kill(pid, SIGKILL)
                }
            }
        }
        cont?.resume(throwing: error)
    }

    private func readyCompletionLocked() -> (() -> Void)? {
        guard !resumed, terminated, stdoutDone, stderrDone else { return nil }
        resumed = true
        let cont = continuation
        continuation = nil
        timeoutWork?.cancel()
        timeoutWork = nil
        drainWork?.cancel()
        drainWork = nil
        outHandle = nil
        errHandle = nil
        let result = AdbClient.RawResult(stdout: stdoutData, stderr: stderrData, exitCode: exitCode)
        return { cont?.resume(returning: result) }
    }
}
