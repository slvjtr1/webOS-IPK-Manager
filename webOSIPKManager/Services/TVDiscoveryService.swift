import Foundation
import Darwin
import Observation

/// Local-network SSDP multicast discovery for LG webOS TVs (`239.255.255.250:1900`).
/// Uses BSD UDP sockets directly — zero external server or backend required.
@MainActor
@Observable
final class TVDiscoveryService {
    var discoveredTVs: [DiscoveredTV] = []
    var isScanning = false
    var errorMessage: String?

    private var scanTask: Task<Void, Never>?

    func startScan() {
        stopScan()
        discoveredTVs = []
        errorMessage = nil
        isScanning = true

        scanTask = Task {
            let found = await Task.detached(priority: .userInitiated) {
                Self.performSSDPScan(timeoutSeconds: 3.5)
            }.value
            guard !Task.isCancelled else { return }

            // Enrich friendlyName / modelName from UPnP Location XML where available
            var enriched: [DiscoveredTV] = []
            for item in found {
                if let loc = item.locationURL, let meta = await Self.fetchFriendlyInfo(from: loc) {
                    enriched.append(DiscoveredTV(
                        name: meta.name ?? item.fallbackName,
                        host: item.host,
                        model: meta.model,
                        serverHeader: item.server
                    ))
                } else {
                    enriched.append(DiscoveredTV(
                        name: item.fallbackName,
                        host: item.host,
                        model: nil,
                        serverHeader: item.server
                    ))
                }
            }
            guard !Task.isCancelled else { return }
            self.discoveredTVs = enriched.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.isScanning = false
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    private struct RawSSDPResult: Sendable {
        let host: String
        let fallbackName: String
        let server: String?
        let locationURL: URL?
    }

    private nonisolated static func performSSDPScan(timeoutSeconds: Double) -> [RawSSDPResult] {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return [] }
        defer { close(sock) }

        var reuse: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 350_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &addr.sin_addr)

        let probes = [
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:lge-com:service:webos-second-screen:1\r\n\r\n",
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        ]

        for probe in probes {
            let bytes = Array(probe.utf8)
            _ = bytes.withUnsafeBytes { rawBuf in
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(sock, rawBuf.baseAddress, rawBuf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var resultsByHost: [String: RawSSDPResult] = [:]
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        while Date() < deadline {
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(sock, &buffer, buffer.count, 0, sa, &senderLen)
                }
            }
            guard count > 0 else { continue }

            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &sender.sin_addr, &ipBuf, socklen_t(INET_ADDRSTRLEN))
            let host = String(cString: ipBuf)
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            let lower = text.lowercased()

            let isLGOrWebOS = lower.contains("webos") || lower.contains("lge") || lower.contains("lg smart") || lower.contains("netcast")
            guard isLGOrWebOS else { continue }

            let server = headerValue(named: "server", in: text)
            let loc = headerValue(named: "location", in: text).flatMap(URL.init(string:))
            if resultsByHost[host] == nil {
                resultsByHost[host] = RawSSDPResult(
                    host: host,
                    fallbackName: "LG webOS TV (\(host))",
                    server: server,
                    locationURL: loc
                )
            }
        }

        return Array(resultsByHost.values)
    }

    private nonisolated static func headerValue(named name: String, in response: String) -> String? {
        for line in response.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).lowercased() == name {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private nonisolated static func fetchFriendlyInfo(from url: URL) async -> (name: String?, model: String?)? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.0
        guard let (data, _) = try? await URLSession(configuration: cfg).data(from: url),
              let xml = String(data: data, encoding: .utf8) else { return nil }
        let name = extractTag("friendlyName", from: xml)
        let model = extractTag("modelName", from: xml)
        return (name, model)
    }

    private nonisolated static func extractTag(_ tag: String, from xml: String) -> String? {
        guard let start = xml.range(of: "<\(tag)>"),
              let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex) else { return nil }
        let val = String(xml[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }
}
