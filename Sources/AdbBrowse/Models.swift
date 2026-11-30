import CoreTransferable
import Foundation
import UniformTypeIdentifiers

// MARK: - Devices

struct DeviceInfo: Identifiable, Hashable {
    let serial: String
    let state: String      // "device", "unauthorized", "offline", ...
    let model: String      // e.g. "Pixel_10"
    var deviceCodename: String = ""   // e.g. "frankel"
    var product: String = ""

    var id: String { serial }

    /// True for an `ip:port` or mDNS (`._adb-tls-…`) serial — i.e. not USB.
    var isWireless: Bool { serial.contains(":") || serial.contains("._") }
    var isMdnsSerial: Bool { serial.contains("._") }
    var isTcpSerial: Bool { !isMdnsSerial && EndpointAddress.parse(serial) != nil }

    /// For mDNS serials like `adb-1A2B3C4D-xyz._adb-tls-connect._tcp`, extract
    /// the mDNS service instance name (`adb-1A2B3C4D-xyz`).
    var mdnsServiceName: String? {
        guard let range = serial.range(of: "._") else { return nil }
        let prefix = String(serial[..<range.lowerBound])
        return prefix.isEmpty ? nil : prefix
    }

    /// Best-effort hardware serial: exact serial for USB, or the embedded
    /// serial inside `adb-<hardwareSerial>-<random>._adb-tls-connect._tcp`.
    var hardwareSerial: String? {
        if !isWireless { return serial }
        guard let instance = mdnsServiceName, instance.hasPrefix("adb-") else { return nil }
        let rest = instance.dropFirst(4)
        // Android formats instance as `adb-<serial>-<6-char-random>`; strip the last `-<suffix>`.
        guard let lastDash = rest.lastIndex(of: "-"), lastDash > rest.startIndex else { return nil }
        return String(rest[..<lastDash])
    }

    /// Host IP/hostname for TCP (`ip:port`) transports.
    var tcpHost: String? {
        guard isTcpSerial else { return nil }
        return EndpointAddress.parse(serial)?.host
    }

    var prettyModel: String { model.replacingOccurrences(of: "_", with: " ") }

    var displayName: String {
        let m = prettyModel
        let suffix = isWireless ? "Wi-Fi" : (serial.count > 16 ? String(serial.prefix(12)) + "…" : serial)
        if state == "device" {
            return m.isEmpty ? serial : "\(m) (\(suffix))"
        }
        return "\(m.isEmpty ? serial : m) — \(state)"
    }

    var transportName: String { isWireless ? "Wi-Fi ADB" : "USB ADB" }
    var transportIcon: String { isWireless ? "wifi" : "cable.connector" }

    var isUsable: Bool { state == "device" }

    /// Model identity shared by transports of the same phone model. Empty when
    /// we have no model info (e.g. unauthorized) so those are never merged.
    var signature: String {
        model.isEmpty && deviceCodename.isEmpty ? "" : "\(model)|\(deviceCodename)|\(product)"
    }

    /// Prefer a usable device, then USB > ip:port > mDNS name, when
    /// collapsing duplicates into one chosen transport.
    var transportRank: Int {
        let serialRank: Int
        if isMdnsSerial { serialRank = 1 }       // adb-…._adb-tls-connect._tcp
        else if isWireless { serialRank = 2 }    // 192.168.1.180:41571 / [fe80::1]:41571
        else { serialRank = 3 }                  // USB serial
        return (isUsable ? 10 : 0) + serialRank
    }

    /// Collapse the multiple `adb devices` entries that refer to one physical
    /// phone (USB + Wi-Fi + mDNS auto-connect) into a single chosen transport,
    /// without ever collapsing two distinct USB phones or two distinct IP hosts.
    static func deduplicated(_ devices: [DeviceInfo]) -> [DeviceInfo] {
        var result: [DeviceInfo] = []

        func canMerge(_ a: DeviceInfo, _ b: DeviceInfo) -> Bool {
            // 1. Exact same hardware serial (e.g. USB + mDNS for the same phone).
            if let ha = a.hardwareSerial, let hb = b.hardwareSerial {
                return ha == hb
            }
            // 2. Same TCP host (e.g. active port + stale offline port for the same phone).
            if let hostA = a.tcpHost, let hostB = b.tcpHost {
                return hostA == hostB
            }
            // 3. Two different USB devices or two different mDNS hardware serials
            //    were already rejected by (1); two different IP hosts by (2).
            //    Only merge a TCP entry with a USB/mDNS entry when they share
            //    model+codename+product (the common USB+Wi-Fi or mDNS+ip:port pair).
            guard !a.signature.isEmpty, a.signature == b.signature else { return false }
            return a.isTcpSerial != b.isTcpSerial
        }

        // Process higher-ranked transports first so a single TCP entry doesn't
        // greedily bridge two distinct USB devices of the same model.
        let ordered = devices.sorted { $0.transportRank > $1.transportRank }
        for device in ordered {
            if let idx = result.firstIndex(where: { canMerge($0, device) }) {
                if device.transportRank > result[idx].transportRank {
                    result[idx] = device
                }
            } else {
                result.append(device)
            }
        }
        return result
    }
}

// MARK: - Root mode

enum RootMode: String {
    case adbdRoot = "adbd root"   // adbd itself runs as root (adb root / userdebug)
    case su = "su"                // wrap commands in `su -c` (Magisk / KernelSU)
    case none = "no root"         // plain shell user
    case unknown = "…"

    var badge: String {
        switch self {
        case .adbdRoot: return "Root (adbd)"
        case .su: return "Root (su)"
        case .none: return "No root"
        case .unknown: return "Detecting…"
        }
    }
}

// MARK: - Remote files

enum RemoteFileType: String {
    case directory, file, symlink, blockDevice, charDevice, socket, fifo, unknown

    init(permissionChar c: Character) {
        switch c {
        case "d": self = .directory
        case "-": self = .file
        case "l": self = .symlink
        case "b": self = .blockDevice
        case "c": self = .charDevice
        case "s": self = .socket
        case "p": self = .fifo
        default: self = .unknown
        }
    }
}

struct RemoteFile: Identifiable, Hashable {
    let name: String
    let directory: String          // the directory it lives in (device path)
    let type: RemoteFileType
    let permissions: String
    let owner: String
    let group: String
    let size: Int64?               // nil for devices/unparseable
    let modified: String           // "2026-06-09 19:44" (sortable as text)
    let linkTarget: String?

    var id: String { path }

    var path: String {
        directory == "/" ? "/" + name : directory + "/" + name
    }

    var isDirectory: Bool { type == .directory }
    /// Symlinks might point at directories; we resolve on navigation.
    var isNavigable: Bool { type == .directory || type == .symlink }

    var sizeText: String {
        guard let size else { return "—" }
        if type == .directory { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var sortableSize: Int64 { size ?? -1 }

    var icon: String {
        switch type {
        case .directory: return "folder.fill"
        case .symlink: return "arrow.triangle.turn.up.right.diamond"
        case .blockDevice, .charDevice: return "memorychip"
        case .socket, .fifo: return "point.3.connected.trianglepath.dotted"
        case .unknown: return "questionmark.square.dashed"
        case .file:
            let ext = (name as NSString).pathExtension.lowercased()
            switch ext {
            case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp": return "photo"
            case "mp4", "mkv", "mov", "avi", "webm": return "film"
            case "mp3", "ogg", "flac", "wav", "m4a", "opus": return "music.note"
            case "apk", "apex": return "shippingbox.fill"
            case "zip", "tar", "gz", "7z", "rar", "xz", "zst": return "doc.zipper"
            case "txt", "log", "md", "json", "xml", "prop", "conf", "rc", "sh": return "doc.text"
            case "pdf": return "doc.richtext"
            case "db", "sqlite": return "cylinder.split.1x2"
            default: return "doc"
            }
        }
    }
}

// MARK: - ls -lA parser (toybox / BusyBox / Android)

enum LsParser {
    // Toybox ISO format: perms nlink owner group (size | maj, min) YYYY-MM-DD HH:MM[:SS] name[ -> target]
    private static let isoPattern =
        #"^([dlcbsp\-?][rwxsStT\-?]{9}[\.\+]?)\s+(\S+)\s+(\S+)\s+(\S+)\s+(?:(\d+)|\d+,\s*\d+|\?)\s+(\d{4}-\d{2}-\d{2}|\?)\s+(\d{2}:\d{2}(?::\d{2})?|\?)\s(.+)$"#
    // BusyBox / BSD format: perms nlink owner group (size | maj, min) Mon DD (HH:MM | YYYY) name[ -> target]
    private static let bsdPattern =
        #"^([dlcbsp\-?][rwxsStT\-?]{9}[\.\+]?)\s+(\S+)\s+(\S+)\s+(\S+)\s+(?:(\d+)|\d+,\s*\d+|\?)\s+([A-Za-z]{3}\s+\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s(.+)$"#
    // Unreadable stat entries: e.g. "d????????? ? ? ? ? ? efs" or "-????????? ? ? ? ? ? my file"
    private static let lenientPattern =
        #"^([dlcbsp\-?][rwxsStT\-?]{9}[\.\+]?)(?:\s+\?)+(?:\s+(.+))$"#

    private static let isoRegex = try! NSRegularExpression(pattern: isoPattern)
    private static let bsdRegex = try! NSRegularExpression(pattern: bsdPattern)
    private static let lenientRegex = try! NSRegularExpression(pattern: lenientPattern)

    static func parse(output: String, directory: String) -> [RemoteFile] {
        var files: [RemoteFile] = []
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine).trimmingCharacters(in: .init(charactersIn: "\r"))
            if line.hasPrefix("total ") || line.hasPrefix("ls:") || line.isEmpty { continue }

            let range = NSRange(line.startIndex..., in: line)
            let match = isoRegex.firstMatch(in: line, range: range)
                ?? bsdRegex.firstMatch(in: line, range: range)

            guard let m = match else {
                if let f = lenientParse(line: line, range: range, directory: directory) {
                    files.append(f)
                }
                continue
            }

            func group(_ i: Int) -> String? {
                guard let r = Range(m.range(at: i), in: line) else { return nil }
                return String(line[r])
            }

            let perms = group(1) ?? "?"
            let owner = group(3) ?? "?"
            let grp = group(4) ?? "?"
            let size = group(5).flatMap { Int64($0) }
            let date = group(6) ?? "?"
            let time = group(7) ?? "?"
            var name = group(8) ?? "?"

            let type = RemoteFileType(permissionChar: perms.first ?? "?")
            var linkTarget: String? = nil
            if type == .symlink, let arrow = name.range(of: " -> ") {
                linkTarget = String(name[arrow.upperBound...])
                name = String(name[..<arrow.lowerBound])
            }
            if name == "." || name == ".." { continue }

            files.append(RemoteFile(
                name: name, directory: directory, type: type,
                permissions: perms, owner: owner, group: grp,
                size: size, modified: date == "?" ? "—" : "\(date) \(time)",
                linkTarget: linkTarget
            ))
        }
        return files
    }

    /// Entries stat couldn't read (e.g. "d????????? ? ? ? ? ? efs") still get listed,
    /// without ever mistaking `ls: ...: Permission denied` error lines for files.
    private static func lenientParse(line: String, range: NSRange, directory: String) -> RemoteFile? {
        guard let m = lenientRegex.firstMatch(in: line, range: range),
              let permRange = Range(m.range(at: 1), in: line),
              let nameRange = Range(m.range(at: 2), in: line) else { return nil }
        let perms = String(line[permRange])
        var name = String(line[nameRange])
        let type = RemoteFileType(permissionChar: perms.first ?? "?")
        var linkTarget: String? = nil
        if type == .symlink, let arrow = name.range(of: " -> ") {
            linkTarget = String(name[arrow.upperBound...])
            name = String(name[..<arrow.lowerBound])
        }
        if name.isEmpty || name == "." || name == ".." { return nil }
        return RemoteFile(
            name: name, directory: directory,
            type: type,
            permissions: perms, owner: "?", group: "?",
            size: nil, modified: "—", linkTarget: linkTarget
        )
    }
}

// MARK: - Wireless (mDNS) discovery

struct MdnsService: Identifiable, Hashable {
    let name: String
    let type: String        // _adb-tls-connect._tcp / _adb-tls-pairing._tcp
    let endpoint: String     // host:port (or [ipv6]:port)

    var id: String { name + "|" + type + "|" + endpoint }
    var isConnect: Bool { type.contains("connect") }
    var isPairing: Bool { type.contains("pairing") }
    var host: String { EndpointAddress.hostOnly(from: endpoint) }
}

struct QrPairing {
    let serviceName: String
    let password: String
    /// Android's "Pair with QR code" payload format.
    var payload: String { "WIFI:T:ADB;S:\(serviceName);P:\(password);;" }
}

// MARK: - Connection diagnostics

struct ConnectionDiagnostics: Equatable {
    var adbPath = ""
    var adbVersion = ""
    var mdnsCheckOutput = ""
    var devicesOutput = ""
    var mdnsOutput = ""
    var knownWirelessEndpoints: [String] = []
    var generatedAt = Date()
}

// MARK: - Android packages

struct AndroidPackage: Identifiable, Hashable {
    let name: String
    let apkPath: String
    var label: String?
    var iconPath: String?

    var id: String { name }
    var displayName: String { label?.isEmpty == false ? label! : name }
    var shortName: String {
        name.split(separator: ".").last.map(String.init) ?? name
    }
}

// MARK: - Logcat

struct LogcatLine: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let level: String
    let tag: String

    /// threadtime format: "MM-DD HH:MM:SS.mmm  PID  TID LEVEL TAG: message".
    /// Level and tag are parsed once here — they're read on every filter pass.
    /// The tag is everything between the level field and the first colon
    /// after it (splitting the whole line on ":" broke on timestamps and on
    /// messages containing colons, so the Quiet filter missed lines).
    init(text: String) {
        self.text = text
        let parts = text.split(separator: " ", omittingEmptySubsequences: true)
        level = parts.count > 4 ? String(parts[4]) : ""
        if parts.count > 5 {
            let afterLevel = parts[5...].joined(separator: " ")
            if let colon = afterLevel.firstIndex(of: ":") {
                tag = String(afterLevel[..<colon]).trimmingCharacters(in: .whitespaces)
            } else {
                tag = ""
            }
        } else {
            tag = ""
        }
    }
}

// MARK: - Favorites

struct BookmarkedPath: Identifiable, Hashable, Codable {
    var name: String
    let path: String

    var id: String { path }
}

// MARK: - Errors

struct AdbError: LocalizedError, Identifiable {
    let id = UUID()
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Drag out to Finder

/// FileRepresentation needs a static export closure; the view model installs
/// one that pulls the file over adb when a drag is dropped in Finder.
enum DragExport {
    nonisolated(unsafe) static var handler: (@Sendable (RemoteFile) async throws -> URL)?
}

extension RemoteFile: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .item) { file in
            guard let handler = DragExport.handler else {
                throw AdbError(message: "No device connected")
            }
            return SentTransferredFile(try await handler(file), allowAccessingOriginalFile: true)
        }
    }
}
