import Foundation

/// Builds a ZIP archive in memory, storing entries uncompressed.
///
/// Exists because a `.docx` is a ZIP of XML parts and Foundation has no archive writer. The
/// alternatives were a third-party dependency or shelling out to `/usr/bin/zip`; both are more
/// machinery than this needs. The stored (uncompressed) method is a legal ZIP that Word, Pages
/// and every unarchiver accept — a transcript is a few tens of kilobytes of text, so the
/// compression nobody gets is worth less than the code nobody has to maintain.
struct ZIPArchive {

    struct Entry {
        /// Path within the archive, e.g. `word/document.xml`. Forward slashes, no leading one.
        let path: String
        let contents: Data
    }

    private var entries: [Entry] = []
    private let modified: Date

    /// - Parameter modified: Timestamp recorded for every entry. Passing a fixed date makes the
    ///   output byte-for-byte reproducible, which is what lets tests compare archives.
    init(modified: Date = Date()) {
        self.modified = modified
    }

    mutating func addFile(path: String, contents: Data) {
        entries.append(Entry(path: path, contents: contents))
    }

    mutating func addFile(path: String, text: String) {
        addFile(path: path, contents: Data(text.utf8))
    }

    /// The finished archive.
    func data() -> Data {
        var payload = Data()
        var central = Data()
        let (time, date) = Self.dosTimestamp(modified)

        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = Self.crc32(entry.contents)
            let size = UInt32(entry.contents.count)
            let offset = UInt32(payload.count)

            // Local file header.
            payload.append(uint32: 0x0403_4B50)
            payload.append(uint16: 20)  // version needed: 2.0, the floor for stored entries
            payload.append(uint16: 0x0800)  // bit 11: names and comments are UTF-8
            payload.append(uint16: 0)  // method 0 = stored
            payload.append(uint16: time)
            payload.append(uint16: date)
            payload.append(uint32: crc)
            payload.append(uint32: size)  // compressed
            payload.append(uint32: size)  // uncompressed
            payload.append(uint16: UInt16(name.count))
            payload.append(uint16: 0)  // no extra field
            payload.append(name)
            payload.append(entry.contents)

            // Matching central directory record.
            central.append(uint32: 0x0201_4B50)
            central.append(uint16: 20)  // version made by
            central.append(uint16: 20)  // version needed
            central.append(uint16: 0x0800)
            central.append(uint16: 0)
            central.append(uint16: time)
            central.append(uint16: date)
            central.append(uint32: crc)
            central.append(uint32: size)
            central.append(uint32: size)
            central.append(uint16: UInt16(name.count))
            central.append(uint16: 0)  // extra
            central.append(uint16: 0)  // comment
            central.append(uint16: 0)  // disk number
            central.append(uint16: 0)  // internal attributes
            central.append(uint32: 0)  // external attributes
            central.append(uint32: offset)
            central.append(name)
        }

        var archive = payload
        let centralOffset = UInt32(archive.count)
        archive.append(central)

        // End of central directory.
        archive.append(uint32: 0x0605_4B50)
        archive.append(uint16: 0)  // this disk
        archive.append(uint16: 0)  // disk holding the central directory
        archive.append(uint16: UInt16(entries.count))
        archive.append(uint16: UInt16(entries.count))
        archive.append(uint32: UInt32(central.count))
        archive.append(uint32: centralOffset)
        archive.append(uint16: 0)  // no archive comment

        return archive
    }

    // MARK: - MS-DOS timestamps

    /// ZIP stores time in the 1980-epoch MS-DOS format: two seconds of resolution, and no way
    /// to express a date before 1980. Anything earlier is clamped rather than wrapped, since a
    /// wrapped date would read as some arbitrary year in the future.
    static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)

        let year = max(1980, parts.year ?? 1980)
        let time =
            UInt16(parts.hour ?? 0) << 11
            | UInt16(parts.minute ?? 0) << 5
            | UInt16((parts.second ?? 0) / 2)
        let day =
            UInt16(year - 1980) << 9
            | UInt16(parts.month ?? 1) << 5
            | UInt16(parts.day ?? 1)
        return (time, day)
    }

    // MARK: - CRC-32

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    /// The IEEE CRC-32 every ZIP reader checks entries against.
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

extension Data {
    /// ZIP is little-endian throughout.
    fileprivate mutating func append(uint16 value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    fileprivate mutating func append(uint32 value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
