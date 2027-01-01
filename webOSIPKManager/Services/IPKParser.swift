import Foundation
import zlib

/// Pure-Swift `.ipk` package inspector.
/// Reads standard Unix `ar` container -> inflates `control.tar.gz` (and optionally `data.tar.gz`)
/// using system `zlib`, then parses POSIX `ustar` tar entries for `control` and `appinfo.json`.
enum IPKParser {
    struct Metadata {
        var packageId: String?
        var displayName: String?
        var version: String?
        var architecture: String?
        var descriptionText: String?
        var vendor: String?
        var warning: String?
    }

    static func inspect(fileURL: URL) -> Metadata {
        var meta = Metadata()
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
            meta.warning = "Unable to read IPK archive metadata."
            return meta
        }

        let arEntries = parseArArchive(data)
        if arEntries.isEmpty {
            meta.warning = "File is not a standard Unix ar (.ipk) archive."
            return meta
        }

        // 1. Parse control.tar.gz / control.tar
        if let controlData = findEntry(namedContaining: "control.tar", in: arEntries) {
            let tarBytes: Data?
            if controlData.name.hasSuffix(".gz") {
                tarBytes = gunzip(controlData.data, maxOutputBytes: 4 * 1024 * 1024)
            } else if controlData.name.hasSuffix(".tar") {
                tarBytes = controlData.data
            } else {
                tarBytes = nil
                meta.warning = "Control archive uses an unsupported compression (\(controlData.name))."
            }

            if let tarBytes,
               let controlEntry = parseTarEntries(tarBytes).first(where: { $0.name.hasSuffix("control") }),
               let text = String(data: controlEntry.data, encoding: .utf8) {
                let fields = parseControlFile(text)
                meta.packageId = fields["package"]
                meta.version = fields["version"]
                meta.architecture = fields["architecture"]
                meta.descriptionText = fields["description"]
                meta.vendor = fields["maintainer"]
                if meta.displayName == nil {
                    meta.displayName = fields["description"]?.isEmpty == false ? fields["description"] : fields["package"]
                }
            }
        }

        // 2. Optionally inspect data.tar.gz for webOS appinfo.json (capped at 20 MB inflation)
        if let dataArchive = findEntry(namedContaining: "data.tar.gz", in: arEntries),
           let tarBytes = gunzip(dataArchive.data, maxOutputBytes: 20 * 1024 * 1024) {
            if let appInfoEntry = parseTarEntries(tarBytes).first(where: { $0.name.hasSuffix("appinfo.json") }),
               let json = try? JSONSerialization.jsonObject(with: appInfoEntry.data) as? [String: Any] {
                if let id = json["id"] as? String, !id.isEmpty { meta.packageId = id }
                if let title = json["title"] as? String, !title.isEmpty { meta.displayName = title }
                if let ver = json["version"] as? String, !ver.isEmpty { meta.version = ver }
                if let vendor = json["vendor"] as? String, !vendor.isEmpty { meta.vendor = vendor }
            }
        }

        if meta.packageId == nil && meta.warning == nil {
            meta.warning = "Package ID could not be read automatically; installation will still attempt transfer."
        }
        return meta
    }

    // MARK: - Unix `ar` reader

    private struct ArchiveEntry {
        let name: String
        let data: Data
    }

    private static func findEntry(namedContaining needle: String, in entries: [ArchiveEntry]) -> ArchiveEntry? {
        entries.first { $0.name.lowercased().contains(needle.lowercased()) }
    }

    private static func parseArArchive(_ data: Data) -> [ArchiveEntry] {
        let magic = Data("!<arch>\n".utf8)
        guard data.count >= 8, data.prefix(8) == magic else { return [] }

        var offset = data.startIndex + 8
        var out: [ArchiveEntry] = []

        while offset + 60 <= data.endIndex {
            let hdr = data[offset..<(offset + 60)]
            let nameRaw = String(data: hdr.prefix(16), encoding: .ascii) ?? ""
            let name = nameRaw.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "/")))
            let sizeRaw = String(data: hdr[(hdr.startIndex + 48)..<(hdr.startIndex + 58)], encoding: .ascii) ?? ""
            guard let size = Int(sizeRaw.trimmingCharacters(in: .whitespaces)), size >= 0 else { break }

            let payloadStart = offset + 60
            let payloadEnd = payloadStart + size
            guard payloadEnd <= data.endIndex else { break }

            let payload = Data(data[payloadStart..<payloadEnd])
            out.append(ArchiveEntry(name: name, data: payload))
            offset = payloadEnd + (size % 2 == 1 ? 1 : 0)
        }
        return out
    }

    // MARK: - POSIX `ustar` tar reader

    private static func parseTarEntries(_ data: Data) -> [ArchiveEntry] {
        var offset = data.startIndex
        var out: [ArchiveEntry] = []

        while offset + 512 <= data.endIndex {
            let hdr = data[offset..<(offset + 512)]
            if hdr.allSatisfy({ $0 == 0 }) { break }

            let nameSlice = hdr[hdr.startIndex..<(hdr.startIndex + 100)]
            let name = readNullTerminatedASCII(nameSlice)

            let sizeSlice = hdr[(hdr.startIndex + 124)..<(hdr.startIndex + 136)]
            let sizeStr = readNullTerminatedASCII(sizeSlice).trimmingCharacters(in: .whitespaces)
            let size = Int(sizeStr, radix: 8) ?? 0

            let payloadStart = offset + 512
            let payloadEnd = payloadStart + max(0, size)
            guard payloadEnd <= data.endIndex else { break }

            if !name.isEmpty && size > 0 {
                out.append(ArchiveEntry(name: name, data: Data(data[payloadStart..<payloadEnd])))
            }
            let padded = ((size + 511) / 512) * 512
            offset = payloadStart + padded
        }
        return out
    }

    private static func readNullTerminatedASCII(_ slice: Data.SubSequence) -> String {
        let bytes = slice.prefix { $0 != 0 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    // MARK: - Gzip inflation using zlib

    private static func gunzip(_ input: Data, maxOutputBytes: Int) -> Data? {
        guard !input.isEmpty else { return nil }
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = input.withUnsafeBytes { rawIn in
            guard let base = rawIn.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base)
            stream.avail_in = uInt(input.count)

            var rc: Int32 = Z_OK
            repeat {
                chunk.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    rc = inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }
                if output.count >= maxOutputBytes {
                    return Z_STREAM_END
                }
            } while rc == Z_OK
            return rc
        }

        return (status == Z_STREAM_END || status == Z_OK) ? output : nil
    }

    // MARK: - Debian/opkg `control` key:value parser

    private static func parseControlFile(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var lastKey: String?
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix(" ") || line.hasPrefix("\t"), let k = lastKey {
                result[k, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
                continue
            }
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let val = parts[1].trimmingCharacters(in: .whitespaces)
            result[key] = val
            lastKey = key
        }
        return result
    }
}
