import Foundation

/// Transport-level failure of a persistent shell (pipe closed, process exited,
/// failed to spawn). Distinct from command timeouts so callers know when a
/// one-shot fallback is appropriate.
struct ShellTransportError: Error {
    let message: String
}

/// A long-lived `adb shell -T` (optionally `exec su`) that runs many commands
/// without re-spawning a process and re-doing the USB/Wi-Fi handshake each time.
/// Commands are framed by unique start and end markers carrying the exit code.
actor DeviceShell {
    private let adbPath: String
    private let serial: String
    private let su: Bool

    private var process: Process?
    private var stdin: FileHandle?
    private var stdoutHandle: FileHandle?
    private var buffer = Data()
    private var streamEnded = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private let queue = ConcurrencyLimiter(slots: 1)

    init(adbPath: String, serial: String, su: Bool) {
        self.adbPath = adbPath
        self.serial = serial
        self.su = su
    }

    func close() {
        reset()
    }

    func run(_ command: String, timeout: TimeInterval) async throws -> ShellResult {
        // Cancellation-aware: a burst of navigations doesn't leave a backlog
        // of obsolete commands each holding the shell in turn.
        guard await queue.acquire() else { throw CancellationError() }
        do {
            try Task.checkCancellation()
            let result = try await execute(command, timeout: timeout)
            await queue.release()
            return result
        } catch {
            await queue.release()
            throw error
        }
    }

    private func execute(_ command: String, timeout: TimeInterval) async throws -> ShellResult {
        if process?.isRunning != true {
            try start()
        }
        guard let stdin else { throw ShellTransportError(message: "shell not running") }

        let nonce = UInt64.random(in: 0..<UInt64.max)
        let startMarker = "__ADBB_S_\(nonce)_"
        let endMarker = "__ADBB_E_\(nonce)_"
        // Start marker strips any shell/su startup banner; trailing plain `echo`
        // guarantees the end marker starts on its own line even when output lacks
        // a trailing newline.
        let script = "echo \(startMarker)\n\(command)\n__r=$?\necho\necho \(endMarker)${__r}\n"
        do {
            try stdin.write(contentsOf: Data(script.utf8))
        } catch {
            reset()
            throw ShellTransportError(message: "device shell went away")
        }

        let deadline = Date().addingTimeInterval(timeout)
        let startMarkerData = Data(startMarker.utf8)
        let endMarkerData = Data(endMarker.utf8)

        // One single deadline timer per command instead of one per chunk.
        let deadlineTask = Task { [weak self] in
            let remaining = max(0.05, deadline.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(remaining))
            await self?.kickWaiter()
        }
        defer { deadlineTask.cancel() }

        return try await withTaskCancellationHandler {
            while true {
                if Task.isCancelled {
                    // Command is still executing on-device; tear down the shell
                    // so its remaining output cannot corrupt the next command.
                    reset()
                    throw CancellationError()
                }
                if let result = parse(startMarker: startMarkerData, endMarker: endMarkerData) {
                    return result
                }
                if streamEnded {
                    reset()
                    throw ShellTransportError(message: "device shell exited")
                }
                if Date() >= deadline {
                    reset()
                    throw AdbError(message: "shell command timed out: \(command.prefix(80))")
                }
                await waitForData()
            }
        } onCancel: {
            Task { await self.kickWaiter() }
        }
    }

    /// Look for "<endMarker><exitcode>\n" in the buffer; on success consume it
    /// and return everything between `startMarker` and `endMarker` (minus the
    /// newline our `echo` added). `scanFrom` remembers how far we've already
    /// looked so multi-megabyte outputs (du -a) aren't rescanned from the start.
    private var scanFrom = 0

    private func parse(startMarker: Data, endMarker: Data) -> ShellResult? {
        let searchStart = min(max(buffer.startIndex, scanFrom), buffer.endIndex)
        guard let endRange = buffer.range(of: endMarker, in: searchStart..<buffer.endIndex) else {
            scanFrom = max(buffer.startIndex, buffer.endIndex - endMarker.count + 1)
            return nil
        }
        scanFrom = endRange.lowerBound   // hold position until the exit-code newline arrives
        let afterMarker = buffer[endRange.upperBound...]
        guard let newline = afterMarker.firstIndex(of: UInt8(ascii: "\n")) else { return nil }

        let code = Int32(String(data: afterMarker[..<newline], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? -1

        var output = buffer[..<endRange.lowerBound]
        if let startRange = output.range(of: startMarker) {
            output = output[startRange.upperBound...]
            if output.first == UInt8(ascii: "\r") { output = output.dropFirst() }
            if output.first == UInt8(ascii: "\n") { output = output.dropFirst() }
        }
        if output.last == UInt8(ascii: "\n") { output = output.dropLast() }   // our echo
        if output.last == UInt8(ascii: "\r") { output = output.dropLast() }
        buffer = Data(buffer[buffer.index(after: newline)...])
        scanFrom = 0

        // stderr is merged into stdout at the fd level, preserving order.
        return ShellResult(
            stdout: String(decoding: output, as: UTF8.self),
            stderr: "",
            exitCode: code
        )
    }

    private func start() throws {
        reset()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adbPath)
        p.arguments = ["-s", serial, "shell", "-T"]
        p.environment = AdbClient.serverEnvironment

        let inPipe = Pipe()
        let outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = outPipe   // merge, kernel preserves write order

        let readHandle = outPipe.fileHandleForReading
        let stream = AsyncStream<Data>(bufferingPolicy: .unbounded) { continuation in
            readHandle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                } else {
                    continuation.yield(data)
                }
            }
            p.terminationHandler = { _ in continuation.finish() }
        }

        do {
            try p.run()
        } catch {
            readHandle.readabilityHandler = nil
            try? readHandle.close()
            try? inPipe.fileHandleForWriting.close()
            throw ShellTransportError(message: "Could not start device shell: \(error.localizedDescription)")
        }

        process = p
        stdin = inPipe.fileHandleForWriting
        stdoutHandle = readHandle
        buffer = Data()
        scanFrom = 0
        streamEnded = false

        pumpTask = Task { [weak self] in
            for await chunk in stream {
                await self?.ingest(chunk)
            }
            await self?.markEnded()
        }

        if su {
            do {
                try stdin?.write(contentsOf: Data("exec su\n".utf8))
            } catch {
                reset()
                throw ShellTransportError(message: "Could not start root shell")
            }
        }
    }

    private func ingest(_ data: Data) {
        buffer.append(data)
        waiter?.resume()
        waiter = nil
    }

    private func markEnded() {
        streamEnded = true
        waiter?.resume()
        waiter = nil
    }

    private func waitForData() async {
        // Re-check before suspending in case cancellation or EOF arrived just now.
        if Task.isCancelled || streamEnded { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            if Task.isCancelled || streamEnded {
                c.resume()
            } else {
                waiter = c
            }
        }
    }

    private func kickWaiter() {
        waiter?.resume()
        waiter = nil
    }

    private func reset() {
        pumpTask?.cancel()
        pumpTask = nil
        stdoutHandle?.readabilityHandler = nil
        try? stdoutHandle?.close()
        stdoutHandle = nil
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        try? stdin?.close()
        stdin = nil
        buffer = Data()
        scanFrom = 0
        streamEnded = false
        waiter?.resume()
        waiter = nil
    }
}

/// Which persistent shell a command runs on. Interactive commands (ls, stat,
/// quick file ops) get their own shell so they never queue behind long-running
/// bulk work (du for the sunburst, find, recursive copies) — previously a
/// storage measurement could block folder navigation for minutes.
enum ShellLane: String, Sendable {
    case interactive, bulk
}

/// One persistent shell per (device, su, lane) triple.
actor ShellPool {
    private var shells: [String: DeviceShell] = [:]

    func shell(adbPath: String, serial: String, su: Bool, lane: ShellLane) -> DeviceShell {
        let key = "\(serial)|\(su ? "su" : "sh")|\(lane.rawValue)"
        if let existing = shells[key] { return existing }
        let fresh = DeviceShell(adbPath: adbPath, serial: serial, su: su)
        shells[key] = fresh
        return fresh
    }

    func invalidate(serial: String) async {
        let prefix = serial + "|"
        let keys = shells.keys.filter { $0.hasPrefix(prefix) }
        for key in keys {
            if let shell = shells.removeValue(forKey: key) {
                await shell.close()
            }
        }
    }

    func invalidateAll() async {
        let all = Array(shells.values)
        shells.removeAll()
        for shell in all {
            await shell.close()
        }
    }
}
