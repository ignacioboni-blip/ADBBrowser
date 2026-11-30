import Darwin
import Foundation

/// Parsed host + port endpoint supporting IPv4 (`192.168.1.50:41234`),
/// hostnames (`phone.local:41234`), and bracketed IPv6 (`[fe80::1]:41234`).
struct EndpointAddress: Equatable, Hashable, Sendable {
    let host: String          // raw host without brackets (e.g. "192.168.1.50" or "fe80::1")
    let port: Int
    let isIPv6: Bool

    /// Canonical `host:port` (or `[host]:port` for IPv6) suitable for `adb`.
    var normalized: String {
        isIPv6 ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Host token formatted for prefixing `:` when prompting for a port.
    var hostDisplay: String {
        isIPv6 ? "[\(host)]" : host
    }

    static func parse(_ raw: String) -> EndpointAddress? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            guard rest.hasPrefix(":"),
                  let port = Int(rest.dropFirst()),
                  (1...65535).contains(port),
                  !host.isEmpty else { return nil }
            return EndpointAddress(host: host, port: port, isIPv6: true)
        }

        // Reject unbracketed IPv6 addresses (multiple colons) or missing port.
        guard let firstColon = trimmed.firstIndex(of: ":"),
              firstColon == trimmed.lastIndex(of: ":") else { return nil }
        let host = String(trimmed[..<firstColon])
        let portStr = String(trimmed[trimmed.index(after: firstColon)...])
        guard !host.isEmpty,
              !host.contains(where: { $0.isWhitespace }),
              let port = Int(portStr),
              (1...65535).contains(port) else { return nil }
        return EndpointAddress(host: host, port: port, isIPv6: false)
    }

    /// Extract the host portion from an endpoint or plain host string.
    static func hostOnly(from raw: String) -> String {
        if let parsed = parse(raw) { return parsed.host }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            return String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
        }
        return trimmed.split(separator: ":").first.map(String.init) ?? trimmed
    }
}

/// Helpers for diagnosing wireless-ADB failures caused by the Mac and the
/// phone sitting on different IP subnets (a common cause of adb's cryptic
/// "protocol fault" or connection timeouts during pairing and connecting).
enum NetworkInfo {
    struct LocalIPv4Interface: Sendable {
        let name: String
        let address: String
        let addressBits: UInt32
        let netmaskBits: UInt32

        var isPhysical: Bool { name.hasPrefix("en") }
        /// Link-local 169.254.0.0/16 addresses aren't routable LAN interfaces.
        var isLinkLocal: Bool { (addressBits & 0xFFFF_0000) == 0xA9FE_0000 }
    }

    /// This Mac's active non-loopback IPv4 interfaces with netmasks.
    static func localIPv4Interfaces() -> [LocalIPv4Interface] {
        var interfaces: [LocalIPv4Interface] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP == IFF_UP, flags & IFF_LOOPBACK == 0 else { continue }
            guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }

            let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let addrBits = UInt32(bigEndian: sin.sin_addr.s_addr)
            guard addrBits != 0 else { continue }

            let maskBits: UInt32
            if let nm = ptr.pointee.ifa_netmask, nm.pointee.sa_family == UInt8(AF_INET) {
                let nmSin = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let rawMask = UInt32(bigEndian: nmSin.sin_addr.s_addr)
                maskBits = rawMask != 0 ? rawMask : 0xFFFF_FF00
            } else {
                maskBits = 0xFFFF_FF00
            }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let r = getnameinfo(sa, socklen_t(sa.pointee.sa_len),
                                &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard r == 0 else { continue }
            let ip = String(cString: host)
            let name = ptr.pointee.ifa_name.map { String(cString: $0) } ?? ""
            let iface = LocalIPv4Interface(name: name, address: ip, addressBits: addrBits, netmaskBits: maskBits)
            if !iface.isLinkLocal {
                interfaces.append(iface)
            }
        }
        // Prefer physical Wi-Fi / Ethernet (`en*`) interfaces first.
        return interfaces.sorted { lhs, rhs in
            if lhs.isPhysical != rhs.isPhysical { return lhs.isPhysical }
            return lhs.name < rhs.name
        }
    }

    /// This Mac's non-loopback, non-link-local IPv4 addresses (e.g. ["192.168.1.218"]).
    static func localIPv4Addresses() -> [String] {
        localIPv4Interfaces().map(\.address)
    }

    static func parseIPv4Bits(_ hostOrEndpoint: String) -> UInt32? {
        let host = EndpointAddress.hostOnly(from: hostOrEndpoint)
        var addr = in_addr()
        guard inet_pton(AF_INET, host, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    /// "192.168.1.180" or "192.168.1.180:41571" → "192.168.1" (its /24 prefix).
    static func subnet24(of hostOrEndpoint: String) -> String? {
        let host = EndpointAddress.hostOnly(from: hostOrEndpoint)
        let octets = host.split(separator: ".")
        guard octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) else { return nil }
        return octets.prefix(3).joined(separator: ".")
    }

    /// True if the target IPv4 address does not fall inside any active local
    /// interface's actual masked subnet (handles /16, /22, /23, /24, etc.).
    static func subnetMismatch(target endpoint: String) -> (mac: String, phone: String)? {
        guard let targetBits = parseIPv4Bits(endpoint) else { return nil }
        let interfaces = localIPv4Interfaces()
        guard !interfaces.isEmpty else { return nil }

        for iface in interfaces {
            if (iface.addressBits & iface.netmaskBits) == (targetBits & iface.netmaskBits) {
                return nil
            }
        }

        let primary = interfaces[0]
        let macLabel = subnet24(of: primary.address).map { $0 + ".x" } ?? primary.address
        let phoneLabel = subnet24(of: endpoint).map { $0 + ".x" } ?? EndpointAddress.hostOnly(from: endpoint)
        return (mac: macLabel, phone: phoneLabel)
    }

    /// Turn a raw pairing or connection failure into a network-aware, actionable message.
    static func connectionErrorMessage(endpoint: String, underlying: String, action: String = "connect") -> String {
        if let m = subnetMismatch(target: endpoint) {
            return """
            Your Mac (\(m.mac)) and phone (\(m.phone)) are on different Wi-Fi networks, \
            so they can't reach each other to \(action). Connect both to the same network — \
            if you use a mesh router (e.g. Deco) behind another router, putting it in \
            Access Point mode collapses everything onto one network.
            """
        }
        return underlying
    }

    static func pairingErrorMessage(endpoint: String, underlying: String) -> String {
        connectionErrorMessage(endpoint: endpoint, underlying: underlying, action: "pair")
    }
}
