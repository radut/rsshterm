import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum RDPFileClipboardError: LocalizedError {
    case unavailable, timeout, localFiles, unsafeList, transfer

    var errorDescription: String? {
        switch self {
        case .unavailable: "The clipboard files are no longer available. Copy them and try again."
        case .timeout: "The remote desktop did not send the file in time."
        case .localFiles: "These files could not be shared. Use readable files and folders with distinct names."
        case .unsafeList: "The remote clipboard contains invalid or conflicting file names."
        case .transfer: "The remote desktop sent an incomplete file."
        }
    }
}

final class RDPClipboardState: Sendable {
    struct Request: Sendable {
        let id: UInt32
        let stream: AsyncStream<Data?>
    }

    private struct Pending: Sendable {
        var id: UInt32 = 0
        var response: AsyncStream<Data?>.Continuation?
    }

    private let pending = Mutex(Pending())
    let offers = AsyncStream.makeStream(of: RDPRemoteFileOffer?.self, bufferingPolicy: .bufferingNewest(1))

    func offer(generation: UInt32, data: Data?) {
        let offer = generation == 0 ? nil : RDPRemoteFileOffer(generation: generation, data: data ?? Data())
        offers.continuation.yield(offer)
    }

    func start() throws -> Request {
        try pending.withLock { state in
            guard state.response == nil else { throw RDPFileClipboardError.unavailable }
            state.id = state.id == .max ? 1 : state.id + 1
            let (stream, continuation) = AsyncStream.makeStream(of: Data?.self)
            state.response = continuation
            return Request(id: state.id, stream: stream)
        }
    }

    func receive(id: UInt32, data: Data?) {
        pending.withLock { state in
            guard state.id == id, let response = state.response else { return }
            state.response = nil
            response.yield(data)
            response.finish()
        }
    }

    func finish() {
        pending.withLock { state in
            state.response?.finish()
            state.response = nil
        }
        offers.continuation.finish()
    }
}

struct RDPLocalFileOffer: ~Copyable {
    private(set) var descriptors: [RDPFileDescriptor] = []
    private(set) var handles: [Int32] = []
    private var names: Set<String> = []

    init(urls: [URL]) throws {
        guard !urls.isEmpty else { throw RDPFileClipboardError.localFiles }
        for url in urls {
            try append(url, components: [url.lastPathComponent])
        }
    }

    deinit { for handle in handles where handle >= 0 { _ = close(handle) } }

    private mutating func append(_ url: URL, components: [String]) throws {
        let relativeName = components.joined(separator: "/")
        guard url.isFileURL, try RDPFileDescriptor.components(relativeName) == components,
              descriptors.count < RDPFileDescriptor.limit,
              names.insert(relativeName.precomposedStringWithCanonicalMapping.lowercased()).inserted
        else { throw RDPFileClipboardError.localFiles }

        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw RDPFileClipboardError.localFiles }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            _ = close(fd)
            throw RDPFileClipboardError.localFiles
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            _ = close(fd)
            descriptors.append(.init(components: components, directory: true, size: nil))
            handles.append(-1)
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try append(child, components: components + [child.lastPathComponent])
            }
        case S_IFREG:
            descriptors.append(.init(components: components, directory: false, size: UInt64(info.st_size)))
            handles.append(fd)
        default:
            _ = close(fd)
            throw RDPFileClipboardError.localFiles
        }
    }
}

public struct RDPRemoteFileOffer: Sendable {
    let generation: UInt32
    let data: Data

    /// Downloads into a private staging folder and publishes the completed batch with one directory rename.
    /// The caller can cancel its task at any time and receives the number of completed bytes.
    public func paste(using session: RDPSession, into destination: URL,
                      progress: @Sendable (UInt64) async -> Void = { _ in }) async throws -> URL {
        let entries = try RDPFileDescriptor.decode(data)
        guard !entries.isEmpty else { throw RDPFileClipboardError.unavailable }
        var types: [String: Bool] = [:]
        func key(_ names: ArraySlice<String>) -> String {
            names.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
        }
        for entry in entries {
            guard types.updateValue(entry.directory, forKey: key(entry.components[...])) == nil
            else { throw RDPFileClipboardError.unsafeList }
        }
        for entry in entries {
            for count in 1..<entry.components.count where types[key(entry.components.prefix(count))] == false {
                throw RDPFileClipboardError.unsafeList
            }
        }

        let manager = FileManager.default
        let id = UUID().uuidString
        let staging = destination.appendingPathComponent(".rdp-" + id, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }

        var transferred: UInt64 = 0
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let target = entry.components.reduce(staging) { $0.appendingPathComponent($1) }
            if entry.directory {
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw RDPFileClipboardError.unsafeList }
            let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let size: UInt64
            if let listedSize = entry.size {
                size = listedSize
            } else {
                let bytes = try await session.readClipboardFile(generation: generation, index: index, offset: 0, count: 0)
                guard bytes.count == 8 else { throw RDPFileClipboardError.transfer }
                size = bytes.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            }
            guard size <= UInt64(Int64.max) - transferred else { throw RDPFileClipboardError.transfer }
            var offset: UInt64 = 0
            while offset < size {
                try Task.checkCancellation()
                let count = UInt32(min(size - offset, 256 * 1024))
                let bytes = try await session.readClipboardFile(generation: generation, index: index, offset: offset,
                                                                count: count)
                guard !bytes.isEmpty, bytes.count <= Int(count) else { throw RDPFileClipboardError.transfer }
                try output.write(contentsOf: bytes)
                offset += UInt64(bytes.count)
                transferred += UInt64(bytes.count)
                await progress(transferred)
            }
            try output.close()
        }
        try Task.checkCancellation()
        let published = destination.appendingPathComponent("Remote Files " + id.prefix(8), isDirectory: true)
        try manager.moveItem(at: staging, to: published)
        return published
    }
}
