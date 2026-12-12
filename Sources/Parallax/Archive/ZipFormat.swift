import Foundation
import Compression

/// One entry in a zip archive's central directory.
struct ZipEntry: Sendable {
    /// Path inside the archive, "/"-separated, without a leading slash. Folders end in "/".
    var name: String
    var method: UInt16
    var flags: UInt16
    var crc: UInt32
    var compressedSize: UInt64
    var size: UInt64
    var localOffset: UInt64
    var modified: Date
    var unixMode: UInt16?
    /// Extra fields Parallax doesn't rewrite itself (AES 0x9901, NTFS times, …), kept verbatim.
    var extra: [UInt8] = []
    /// The original DOS time (low 16 bits) and date (high 16 bits). Kept because ZipCrypto's password
    /// check byte can come from the time, so recomputing it from `modified` would break the password.
    var dosStamp: UInt32?

    var isDirectory: Bool { name.hasSuffix("/") }
    var isEncrypted: Bool { flags & 1 != 0 }
    /// Data descriptor after the data (general purpose bit 3).
    var hasDescriptor: Bool { flags & 8 != 0 }

    /// Flags carried over when an entry is rewritten: encryption, deflate options, descriptor, strong encryption.
    static let keptFlags: UInt16 = 0x004F
}

enum ZipError: LocalizedError {
    case notZip(String)
    case corrupt(String)
    case unsupported(String)
    case encrypted(String)
    case checksum(String)

    var errorDescription: String? {
        switch self {
        case .notZip(let n): "“\(n)” isn’t a zip archive Parallax can read."
        case .corrupt(let n): "“\(n)” is damaged or incomplete."
        case .unsupported(let what): "\(what) isn’t supported. Open the archive with Archive Utility instead."
        case .encrypted(let n): "“\(n)” is password-protected. Open the archive with Archive Utility to extract it."
        case .checksum(let n): "“\(n)” failed its checksum; the archive may be damaged."
        }
    }
}

// MARK: - Byte helpers

struct ByteReader {
    let bytes: [UInt8]
    var pos = 0
    init(_ bytes: [UInt8], at pos: Int = 0) { self.bytes = bytes; self.pos = pos }

    var remaining: Int { bytes.count - pos }
    mutating func u8() -> UInt8 { defer { pos += 1 }; return pos < bytes.count ? bytes[pos] : 0 }
    mutating func u16() -> UInt16 { UInt16(u8()) | UInt16(u8()) << 8 }
    mutating func u32() -> UInt32 { UInt32(u16()) | UInt32(u16()) << 16 }
    mutating func u64() -> UInt64 { UInt64(u32()) | UInt64(u32()) << 32 }
    mutating func take(_ n: Int) -> [UInt8] {
        let end = min(bytes.count, pos + max(0, n))
        defer { pos = end }
        return Array(bytes[min(pos, end)..<end])
    }
}

struct ByteWriter {
    var bytes: [UInt8] = []
    mutating func u16(_ v: UInt16) { bytes += [UInt8(v & 0xFF), UInt8(v >> 8)] }
    mutating func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
    mutating func u64(_ v: UInt64) { u32(UInt32(v & 0xFFFF_FFFF)); u32(UInt32(v >> 32)) }
    mutating func append(_ b: [UInt8]) { bytes += b }
}

// MARK: - CRC-32

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func update(_ crc: UInt32, _ data: UnsafeRawBufferPointer) -> UInt32 {
        var c = ~crc
        table.withUnsafeBufferPointer { t in
            for b in data { c = t[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return ~c
    }

    static func update(_ crc: UInt32, _ data: Data) -> UInt32 { data.withUnsafeBytes { update(crc, $0) } }
}

// MARK: - Raw deflate (streaming)

/// Streams raw DEFLATE (RFC 1951) through Apple's Compression framework.
final class Deflate {
    private let stream: UnsafeMutablePointer<compression_stream>
    private var finished = false
    private static let chunk = 64 * 1024

    init(encode: Bool) throws {
        stream = .allocate(capacity: 1)
        let status = compression_stream_init(stream, encode ? COMPRESSION_STREAM_ENCODE : COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard status == COMPRESSION_STATUS_OK else { stream.deallocate(); throw ZipError.unsupported("Compression") }
    }

    deinit {
        compression_stream_destroy(stream)
        stream.deallocate()
    }

    /// True once a decoder has seen the end of the deflate stream.
    var isFinished: Bool { finished }

    /// Feeds `input` and hands every produced block to `emit`. Pass `final` with the last input when encoding.
    func process(_ input: Data, final: Bool, emit: (Data) throws -> Void) throws {
        guard !finished else { return }
        var out = Data(count: Self.chunk)
        let flags = final ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
        try input.withUnsafeBytes { (inp: UnsafeRawBufferPointer) in
            var one: UInt8 = 0
            try withUnsafePointer(to: &one) { dummy in
                stream.pointee.src_ptr = inp.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? dummy
                stream.pointee.src_size = inp.count
                while true {
                    let status = out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) -> compression_status in
                        stream.pointee.dst_ptr = o.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        stream.pointee.dst_size = o.count
                        return compression_stream_process(stream, flags)
                    }
                    let produced = Self.chunk - stream.pointee.dst_size
                    if produced > 0 { try emit(out.prefix(produced)) }
                    if status == COMPRESSION_STATUS_ERROR { throw ZipError.corrupt("Compressed data") }
                    if status == COMPRESSION_STATUS_END { finished = true; return }
                    // More to do while input remains, while the output buffer filled up, or until a finalize completes.
                    if stream.pointee.src_size == 0 && stream.pointee.dst_size > 0 && (!final || produced == 0) { return }
                }
            }
        }
    }
}

// MARK: - DOS dates

enum DOSTime {
    static func date(time: UInt16, date: UInt16) -> Date {
        var c = DateComponents()
        c.year = 1980 + Int(date >> 9)
        c.month = max(1, Int((date >> 5) & 0xF))
        c.day = max(1, Int(date & 0x1F))
        c.hour = Int(time >> 11)
        c.minute = Int((time >> 5) & 0x3F)
        c.second = Int(time & 0x1F) * 2
        return Calendar.current.date(from: c) ?? Date(timeIntervalSince1970: 315_532_800)
    }

    static func encode(_ d: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let year = min(max((c.year ?? 1980) - 1980, 0), 127)
        let date = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        return (time, date)
    }
}

// MARK: - Reading

enum ZipReader {
    static let localSig: UInt32 = 0x0403_4B50
    static let centralSig: UInt32 = 0x0201_4B50
    static let endSig: UInt32 = 0x0605_4B50
    static let end64Sig: UInt32 = 0x0606_4B50
    static let locatorSig: UInt32 = 0x0706_4B50

    struct Directory {
        var entries: [ZipEntry]
        /// Where the central directory starts, i.e. the end of the entry data.
        var centralOffset: UInt64
    }

    static func read(_ url: URL) throws -> Directory {
        let name = url.lastPathComponent
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let fileSize = try h.seekToEnd()
        guard fileSize >= 22 else { throw ZipError.notZip(name) }

        // The end record sits in the last 22 bytes plus up to 64 KB of comment.
        let tailLen = min(fileSize, 22 + 65_535 + 20)
        try h.seek(toOffset: fileSize - tailLen)
        let tail = [UInt8](try h.read(upToCount: Int(tailLen)) ?? Data())
        var endPos = -1
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4B, tail[i + 2] == 0x05, tail[i + 3] == 0x06 { endPos = i; break }
            i -= 1
        }
        guard endPos >= 0 else { throw ZipError.notZip(name) }
        var r = ByteReader(tail, at: endPos + 4)
        _ = r.u16(); _ = r.u16(); _ = r.u16()
        var count = UInt64(r.u16())
        var cdSize = UInt64(r.u32())
        var cdOffset = UInt64(r.u32())

        // Zip64: the locator sits just before the end record.
        if endPos >= 20 {
            var l = ByteReader(tail, at: endPos - 20)
            if l.u32() == locatorSig {
                _ = l.u32()
                let off64 = l.u64()
                try h.seek(toOffset: off64)
                var z = ByteReader([UInt8](try h.read(upToCount: 56) ?? Data()))
                if z.u32() == end64Sig {
                    _ = z.u64(); _ = z.u16(); _ = z.u16(); _ = z.u32(); _ = z.u32(); _ = z.u64()
                    count = z.u64(); cdSize = z.u64(); cdOffset = z.u64()
                }
            }
        }
        guard cdOffset + cdSize <= fileSize, cdSize < 1 << 31 else { throw ZipError.corrupt(name) }
        try h.seek(toOffset: cdOffset)
        let cd = [UInt8](try h.read(upToCount: Int(cdSize)) ?? Data())
        var c = ByteReader(cd)
        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(min(count, 1_000_000)))
        while c.remaining >= 46 {
            guard c.u32() == centralSig else { break }
            let madeBy = c.u16(); _ = c.u16()
            let flags = c.u16(), method = c.u16(), time = c.u16(), date = c.u16()
            let crc = c.u32()
            var comp = UInt64(c.u32()), size = UInt64(c.u32())
            let nameLen = Int(c.u16()), extraLen = Int(c.u16()), commentLen = Int(c.u16())
            _ = c.u16(); _ = c.u16()
            let external = c.u32()
            var offset = UInt64(c.u32())
            let rawName = c.take(nameLen)
            let extra = c.take(extraLen)
            _ = c.take(commentLen)

            var modified = DOSTime.date(time: time, date: date)
            var x = ByteReader(extra)
            while x.remaining >= 4 {
                let tag = x.u16(), len = Int(x.u16())
                var f = ByteReader(x.take(len))
                if tag == 0x0001 {
                    if size == 0xFFFF_FFFF { size = f.u64() }
                    if comp == 0xFFFF_FFFF { comp = f.u64() }
                    if offset == 0xFFFF_FFFF { offset = f.u64() }
                } else if tag == 0x5455, len >= 5 {
                    if f.u8() & 1 != 0 { modified = Date(timeIntervalSince1970: TimeInterval(Int32(bitPattern: f.u32()))) }
                }
            }
            var entryName = decodeName(rawName, utf8: flags & 0x800 != 0)
            entryName = normalize(entryName)
            guard !entryName.isEmpty, entryName != "/" else { continue }
            let mode: UInt16? = madeBy >> 8 == 3 ? UInt16(external >> 16) : nil
            entries.append(ZipEntry(name: entryName, method: method, flags: flags, crc: crc, compressedSize: comp, size: size,
                                    localOffset: offset, modified: modified, unixMode: mode == 0 ? nil : mode,
                                    extra: keptExtras(extra), dosStamp: UInt32(time) | UInt32(date) << 16))
        }
        return Directory(entries: entries, centralOffset: cdOffset)
    }

    private static func decodeName(_ raw: [UInt8], utf8: Bool) -> String {
        if let s = String(bytes: raw, encoding: .utf8) { return s }
        let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
        return String(bytes: raw, encoding: cp437) ?? String(decoding: raw, as: UTF8.self)
    }

    /// Windows separators, leading "./" and "/" removed; ".." parts dropped so nothing escapes the archive.
    static func normalize(_ name: String) -> String {
        let isDir = name.hasSuffix("/") || name.hasSuffix("\\")
        let parts = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
            .filter { $0 != "." && $0 != ".." && !$0.isEmpty }
        guard !parts.isEmpty else { return "" }
        return parts.joined(separator: "/") + (isDir ? "/" : "")
    }

    /// Every extra field except zip64 sizes (0x0001) and the Unix timestamp (0x5455), which the writer makes itself.
    static func keptExtras(_ extra: [UInt8]) -> [UInt8] {
        var x = ByteReader(extra), out: [UInt8] = []
        while x.remaining >= 4 {
            let start = x.pos
            let tag = x.u16(), len = Int(x.u16())
            guard len <= x.remaining else { break }
            _ = x.take(len)
            if tag != 0x0001 && tag != 0x5455 { out += extra[start..<x.pos] }
        }
        return out
    }

    /// Offset of an entry's compressed bytes (after its local header).
    static func dataOffset(_ h: FileHandle, _ e: ZipEntry, archiveName: String) throws -> UInt64 {
        try localHeader(h, e, archiveName: archiveName).dataStart
    }

    /// Where the entry's data starts, and the local header's extra fields worth keeping.
    static func localHeader(_ h: FileHandle, _ e: ZipEntry, archiveName: String) throws -> (dataStart: UInt64, extra: [UInt8]) {
        try h.seek(toOffset: e.localOffset)
        var r = ByteReader([UInt8](try h.read(upToCount: 30) ?? Data()))
        guard r.remaining == 30, r.u32() == localSig else { throw ZipError.corrupt(archiveName) }
        r.pos = 26
        let n = UInt64(r.u16()), x = Int(r.u16())
        try h.seek(toOffset: e.localOffset + 30 + n)
        let extra = [UInt8](try h.read(upToCount: x) ?? Data())
        guard extra.count == x else { throw ZipError.corrupt(archiveName) }
        return (e.localOffset + 30 + n + UInt64(x), keptExtras(extra))
    }

    /// Streams an entry's uncompressed bytes to `emit`, verifying the CRC.
    static func extract(_ h: FileHandle, _ e: ZipEntry, archiveName: String, emit: (Data) throws -> Void) throws {
        let display = (e.name as NSString).lastPathComponent
        if e.isEncrypted { throw ZipError.encrypted(display) }
        guard e.method == 0 || e.method == 8 else {
            throw ZipError.unsupported("This archive’s compression method (\(e.method))")
        }
        try h.seek(toOffset: try dataOffset(h, e, archiveName: archiveName))
        var left = e.compressedSize
        var crc: UInt32 = 0
        let inflater = e.method == 8 ? try Deflate(encode: false) : nil
        while left > 0 {
            let n = Int(min(left, 256 * 1024))
            guard let d = try h.read(upToCount: n), !d.isEmpty else { throw ZipError.corrupt(archiveName) }
            left -= UInt64(d.count)
            if let inflater {
                try inflater.process(d, final: left == 0) { o in crc = CRC32.update(crc, o); try emit(o) }
            } else {
                crc = CRC32.update(crc, d); try emit(d)
            }
        }
        if crc != e.crc { throw ZipError.checksum(display) }
    }
}

// MARK: - Writing

/// A file's bytes ready to go into an archive: already compressed (or stored) in a staging file.
struct StagedData: Sendable {
    let file: URL
    let method: UInt16
    let crc: UInt32
    let compressedSize: UInt64
    let size: UInt64
}

enum ZipWriter {
    static let madeBy: UInt16 = 0x031E   // Unix, spec 3.0

    /// Extensions whose contents are already compressed; these are stored rather than deflated.
    static let precompressed: Set<String> = [
        "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "jpg", "jpeg", "png", "gif", "heic", "heif", "webp",
        "mp3", "m4a", "aac", "mp4", "m4v", "mov", "mkv", "avi", "dmg", "pkg", "docx", "xlsx", "pptx", "pages",
        "numbers", "key", "epub", "jar", "apk", "ipa", "woff", "woff2",
    ]

    /// Compresses (or copies) a local file into a staging file, reporting progress and honouring cancel.
    static func stage(_ source: URL, in dir: URL, control: TransferControl, progress: ByteProgress) throws -> StagedData {
        let staged = dir.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: staged.path, contents: nil)
        let out = try FileHandle(forWritingTo: staged)
        defer { try? out.close() }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let store = precompressed.contains(source.pathExtension.lowercased())
        let deflater = store ? nil : try Deflate(encode: true)
        var crc: UInt32 = 0, size: UInt64 = 0, comp: UInt64 = 0
        let write: (Data) throws -> Void = { d in try out.write(contentsOf: d); comp += UInt64(d.count) }
        while true {
            try control.check()
            let d = try input.read(upToCount: 256 * 1024) ?? Data()
            crc = CRC32.update(crc, d)
            size += UInt64(d.count)
            if let deflater { try deflater.process(d, final: d.isEmpty, emit: write) } else { try write(d) }
            progress(Int64(d.count))
            if d.isEmpty { break }
        }
        // Didn't shrink: store the original bytes instead.
        if !store && comp >= size && size > 0 {
            try out.truncate(atOffset: 0)
            try input.seek(toOffset: 0)
            while let d = try input.read(upToCount: 256 * 1024), !d.isEmpty { try out.write(contentsOf: d) }
            return StagedData(file: staged, method: 0, crc: crc, compressedSize: size, size: size)
        }
        return StagedData(file: staged, method: store ? 0 : 8, crc: crc, compressedSize: comp, size: size)
    }

    private static func timestampExtra(_ d: Date) -> [UInt8] {
        var w = ByteWriter()
        w.u16(0x5455); w.u16(5); w.append([1])
        w.u32(UInt32(bitPattern: Int32(clamping: Int64(d.timeIntervalSince1970))))
        return w.bytes
    }

    /// The DOS time and date to write: the original ones when an entry is copied, otherwise from `modified`.
    private static func dos(_ stamp: UInt32?, _ modified: Date) -> (time: UInt16, date: UInt16) {
        if let stamp { return (UInt16(stamp & 0xFFFF), UInt16(stamp >> 16)) }
        return DOSTime.encode(modified)
    }

    /// Writes a local header; returns the entry as it will appear in the central directory.
    /// `flags`, `keep` (local extras) and `dosStamp` carry an existing entry's details over unchanged.
    /// With the descriptor flag the sizes go in a data descriptor; call `writeDescriptor` after the data.
    static func writeLocal(_ h: FileHandle, name: String, method: UInt16, crc: UInt32, compressedSize: UInt64, size: UInt64,
                           modified: Date, mode: UInt16?, flags: UInt16 = 0, keep: [UInt8] = [], centralExtra: [UInt8] = [],
                           dosStamp: UInt32? = nil) throws -> ZipEntry {
        let offset = try h.offset()
        let nameBytes = Array(name.utf8)
        let flags = flags & ZipEntry.keptFlags | 0x800   // UTF-8 names
        let descriptor = flags & 8 != 0
        let big = size >= 0xFFFF_FFFF || compressedSize >= 0xFFFF_FFFF
        var extra = timestampExtra(modified)
        if big {
            var z = ByteWriter()
            z.u16(0x0001); z.u16(16); z.u64(descriptor ? 0 : size); z.u64(descriptor ? 0 : compressedSize)
            extra += z.bytes
        }
        if extra.count + keep.count <= 0xFFFF { extra += keep }
        let d = dos(dosStamp, modified)
        var w = ByteWriter()
        w.u32(ZipReader.localSig)
        w.u16(big ? 45 : 20)
        w.u16(flags)
        w.u16(method)
        w.u16(d.time); w.u16(d.date)
        w.u32(descriptor ? 0 : crc)
        w.u32(big ? 0xFFFF_FFFF : descriptor ? 0 : UInt32(compressedSize))
        w.u32(big ? 0xFFFF_FFFF : descriptor ? 0 : UInt32(size))
        w.u16(UInt16(nameBytes.count)); w.u16(UInt16(extra.count))
        w.append(nameBytes); w.append(extra)
        try h.write(contentsOf: Data(w.bytes))
        return ZipEntry(name: name, method: method, flags: flags, crc: crc, compressedSize: compressedSize, size: size,
                        localOffset: offset, modified: modified, unixMode: mode, extra: centralExtra, dosStamp: dosStamp)
    }

    /// The data descriptor that follows an entry's data when it has the descriptor flag.
    static func writeDescriptor(_ h: FileHandle, _ e: ZipEntry) throws {
        var w = ByteWriter()
        w.u32(0x0807_4B50); w.u32(e.crc)
        if e.size >= 0xFFFF_FFFF || e.compressedSize >= 0xFFFF_FFFF { w.u64(e.compressedSize); w.u64(e.size) }
        else { w.u32(UInt32(e.compressedSize)); w.u32(UInt32(e.size)) }
        try h.write(contentsOf: Data(w.bytes))
    }

    /// Writes the central directory and end records for `entries`, starting at the handle's current offset.
    static func writeCentral(_ h: FileHandle, _ entries: [ZipEntry]) throws {
        let start = try h.offset()
        var w = ByteWriter()
        for e in entries {
            let nameBytes = Array(e.name.utf8)
            var z = ByteWriter()
            if e.size >= 0xFFFF_FFFF { z.u64(e.size) }
            if e.compressedSize >= 0xFFFF_FFFF { z.u64(e.compressedSize) }
            if e.localOffset >= 0xFFFF_FFFF { z.u64(e.localOffset) }
            var extra = timestampExtra(e.modified)
            if !z.bytes.isEmpty {
                var head = ByteWriter(); head.u16(0x0001); head.u16(UInt16(z.bytes.count))
                extra += head.bytes + z.bytes
            }
            if extra.count + e.extra.count <= 0xFFFF { extra += e.extra }
            let d = dos(e.dosStamp, e.modified)
            let mode = e.unixMode ?? (e.isDirectory ? 0o040755 : 0o100644)
            w.u32(ZipReader.centralSig)
            w.u16(madeBy)
            w.u16(z.bytes.isEmpty ? 20 : 45)
            w.u16(e.flags & ZipEntry.keptFlags | 0x800)
            w.u16(e.method)
            w.u16(d.time); w.u16(d.date)
            w.u32(e.crc)
            w.u32(e.compressedSize >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(e.compressedSize))
            w.u32(e.size >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(e.size))
            w.u16(UInt16(nameBytes.count)); w.u16(UInt16(extra.count)); w.u16(0)
            w.u16(0); w.u16(0)
            w.u32(UInt32(mode) << 16 | (e.isDirectory ? 0x10 : 0))
            w.u32(e.localOffset >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(e.localOffset))
            w.append(nameBytes); w.append(extra)
            if w.bytes.count > 1 << 20 { try h.write(contentsOf: Data(w.bytes)); w.bytes.removeAll(keepingCapacity: true) }
        }
        try h.write(contentsOf: Data(w.bytes))
        let end = try h.offset()
        let cdSize = end - start
        var t = ByteWriter()
        let needs64 = entries.count >= 0xFFFF || start >= 0xFFFF_FFFF || cdSize >= 0xFFFF_FFFF
        if needs64 {
            t.u32(ZipReader.end64Sig); t.u64(44); t.u16(madeBy); t.u16(45); t.u32(0); t.u32(0)
            t.u64(UInt64(entries.count)); t.u64(UInt64(entries.count)); t.u64(cdSize); t.u64(start)
            t.u32(ZipReader.locatorSig); t.u32(0); t.u64(end); t.u32(1)
        }
        let count16 = UInt16(min(entries.count, 0xFFFF))
        t.u32(ZipReader.endSig); t.u16(0); t.u16(0); t.u16(count16); t.u16(count16)
        t.u32(cdSize >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(cdSize))
        t.u32(start >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(start))
        t.u16(0)
        try h.write(contentsOf: Data(t.bytes))
    }

    /// Copies `count` bytes from `src` (already positioned) to `dst`.
    static func copy(_ src: FileHandle, to dst: FileHandle, count: UInt64) throws {
        var left = count
        while left > 0 {
            guard let d = try src.read(upToCount: Int(min(left, 1 << 20))), !d.isEmpty else { throw ZipError.corrupt("Archive data") }
            try dst.write(contentsOf: d)
            left -= UInt64(d.count)
        }
    }
}

extension TransferControl {
    /// Synchronous checkpoint for blocking work: waits while paused, throws once cancelled.
    func check() throws {
        while isPaused && !isCancelled { Thread.sleep(forTimeInterval: 0.15) }
        if isCancelled { throw CancellationError() }
    }
}
