import CRSSHRDP
import Foundation

public struct RDPUSBDevice: Identifiable, Sendable, Equatable {
    /// The port path identifies identical devices independently of the address USB assigns on each connection.
    public struct ID: Codable, Hashable, Sendable {
        public let vendor: UInt16
        public let product: UInt16
        public let bus: UInt8
        public let ports: [UInt8]

        public init(vendor: UInt16, product: UInt16, bus: UInt8, ports: [UInt8]) {
            self.vendor = vendor
            self.product = product
            self.bus = bus
            self.ports = ports
        }

        public var label: String { String(format: "%04x:%04x", vendor, product) }
    }

    public let id: ID
    public let address: UInt8
    public let name: String
    public var serial: String? = nil
    public var claimed = false
    public var storage = false

    public init(id: ID, address: UInt8, name: String, serial: String? = nil,
                claimed: Bool = false, storage: Bool = false) {
        self.id = id
        self.address = address
        self.name = name
        self.serial = serial
        self.claimed = claimed
        self.storage = storage
    }

    public struct Identity: Codable, Hashable, Sendable {
        public let vendor: UInt16
        public let product: UInt16
        public let serial: String?
    }

    public var identity: Identity { Identity(vendor: id.vendor, product: id.product, serial: serial) }

    public static func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        Thread.detachNewThread {
            var retained = continuation
            withUnsafeMutablePointer(to: &retained) { pointer in
                rssh_rdp_usb_watch({ raw in
                    raw?.assumingMemoryBound(to: AsyncStream<Void>.Continuation.self).pointee.yield(())
                }, pointer)
            }
            continuation.finish()
        }
        return stream
    }

    public static var available: Bool { rssh_rdp_supports_usb() != 0 }

    public static func connected() -> [RDPUSBDevice] {
        guard available else { return [] }
        var devices = [rssh_rdp_usb_device](repeating: .init(), count: 128)
        let count = devices.withUnsafeMutableBufferPointer {
            rssh_rdp_usb_devices($0.baseAddress, UInt32($0.count))
        }
        return devices.prefix(Int(count)).map { device in
            let ports = withUnsafeBytes(of: device.ports) { Array($0.prefix(Int(device.port_count))) }
            let id = ID(vendor: device.vendor, product: device.product, bus: device.bus, ports: ports)
            let name = withUnsafeBytes(of: device.name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            let serial = withUnsafeBytes(of: device.serial) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            return RDPUSBDevice(id: id, address: device.address,
                                name: name.isEmpty ? "USB device " + id.label : name,
                                serial: serial.isEmpty ? nil : serial, claimed: device.claimed != 0,
                                storage: device.storage != 0)
        }.sorted { ($0.id.bus, $0.address) < ($1.id.bus, $1.address) }
    }

    public static func selected(_ ids: Set<ID>, from connected: [RDPUSBDevice]) -> [RDPUSBDevice] {
        var remaining = ids
        return connected.filter { !$0.claimed && remaining.remove($0.id) != nil }
    }
}
