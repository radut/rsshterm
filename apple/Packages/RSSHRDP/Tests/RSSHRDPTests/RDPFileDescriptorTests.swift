import Foundation
import Testing
@testable import RSSHRDP

struct RDPFileDescriptorTests {
    @Test func descriptorRoundTripIncludesEmptyFilesDirectoriesAndLargeSizes() throws {
        let files: [RDPFileDescriptor] = [
            .init(components: ["Demo"], directory: true, size: nil),
            .init(components: ["Demo", "résumé 📁.txt"], directory: false, size: 0),
            .init(components: ["large.dat"], directory: false, size: 0x1_2345_6789)
        ]
        let bytes = try RDPFileDescriptor.encode(files)
        #expect(bytes.count == 4 + 592 * files.count)
        #expect(bytes.prefix(4) == Data([3, 0, 0, 0]))
        #expect(try RDPFileDescriptor.decode(bytes) == files)
    }

    @Test(arguments: ["", ".", "..", "../bad", "file/../bad", "a\\..\\b", "a//b",
                      "/absolute", "\\absolute", "C:\\file", "x\0y", String(repeating: "x", count: 260)])
    func rejectsUnsafeNames(_ name: String) {
        #expect(throws: RDPFileDescriptor.Invalid.name) { try RDPFileDescriptor.components(name) }
    }

    @Test func rejectsTruncatedOrUnterminatedDescriptors() throws {
        var bytes = try RDPFileDescriptor.encode([.init(components: ["ok"], directory: false, size: 12)])
        #expect(throws: RDPFileDescriptor.Invalid.list) { try RDPFileDescriptor.decode(bytes.dropLast()) }
        bytes.replaceSubrange(76..<bytes.count, with: repeatElement(65, count: bytes.count - 76))
        #expect(throws: RDPFileDescriptor.Invalid.name) { try RDPFileDescriptor.decode(bytes) }
    }
}
