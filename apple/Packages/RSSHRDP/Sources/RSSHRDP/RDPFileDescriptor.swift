import Foundation

/// The FileGroupDescriptorW format used by the RDP clipboard channel.
struct RDPFileDescriptor: Equatable, Sendable {
    let components: [String]
    let directory: Bool
    let size: UInt64?

    static let limit = 4096
    private static let recordSize = 592
    private static let nameOffset = 72
    private static let attributesFlag: UInt32 = 0x04
    private static let sizeFlag: UInt32 = 0x40

    enum Invalid: LocalizedError {
        case name, list

        var errorDescription: String? {
            switch self {
            case .name: "The remote clipboard contains a file name that cannot be used safely."
            case .list: "The remote clipboard sent an invalid file list."
            }
        }
    }

    static func components(_ name: String) throws -> [String] {
        let parts = name.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/")
        guard name.utf16.count < 260, parts.count <= 32,
              parts.allSatisfy({ part in
                  !part.isEmpty && part != "." && part != ".." && part.utf8.count <= 255
                      && !part.contains(":") && !part.unicodeScalars.contains(where: { $0.value < 32 })
              }) else { throw Invalid.name }
        return parts
    }

    static func encode(_ files: [Self]) throws -> Data {
        guard files.count <= limit else { throw Invalid.list }
        var bytes = Data(count: 4 + files.count * recordSize)
        put(UInt32(files.count), at: 0, in: &bytes)
        for (index, file) in files.enumerated() {
            let name = file.components.joined(separator: "\\")
            guard try components(name) == file.components else { throw Invalid.name }
            let start = 4 + index * recordSize
            put(attributesFlag | (file.size == nil ? 0 : sizeFlag), at: start, in: &bytes)
            put(file.directory ? UInt32(0x10) : UInt32(0x80), at: start + 36, in: &bytes)
            if let size = file.size {
                put(UInt32(truncatingIfNeeded: size >> 32), at: start + 64, in: &bytes)
                put(UInt32(truncatingIfNeeded: size), at: start + 68, in: &bytes)
            }
            for (offset, unit) in name.utf16.enumerated() {
                put(unit, at: start + nameOffset + offset * 2, in: &bytes)
            }
        }
        return bytes
    }

    static func decode(_ bytes: Data) throws -> [Self] {
        guard bytes.count >= 4 else { throw Invalid.list }
        let count = Int(read(UInt32.self, at: 0, in: bytes))
        guard count <= limit, bytes.count == 4 + count * recordSize else { throw Invalid.list }
        return try (0..<count).map { index in
            let start = 4 + index * recordSize
            let flags = read(UInt32.self, at: start, in: bytes)
            let attrs = read(UInt32.self, at: start + 36, in: bytes)
            let nameStart = start + nameOffset
            let units = (0..<260).lazy.map { read(UInt16.self, at: nameStart + $0 * 2, in: bytes) }
            guard let terminator = units.firstIndex(of: 0),
                  let name = String(bytes: units.prefix(upTo: terminator).flatMap({
                      [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)]
                  }), encoding: .utf16LittleEndian) else { throw Invalid.name }
            let high = UInt64(read(UInt32.self, at: start + 64, in: bytes))
            let low = UInt64(read(UInt32.self, at: start + 68, in: bytes))
            let directory = flags & attributesFlag != 0 && attrs & 0x10 != 0
            return Self(components: try components(name), directory: directory,
                        size: flags & sizeFlag == 0 ? nil : high << 32 | low)
        }
    }

    private static func put<T: FixedWidthInteger>(_ value: T, at offset: Int, in bytes: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { bytes.replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }

    private static func read<T: FixedWidthInteger>(_ type: T.Type, at offset: Int, in bytes: Data) -> T {
        bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type)) }
    }
}
