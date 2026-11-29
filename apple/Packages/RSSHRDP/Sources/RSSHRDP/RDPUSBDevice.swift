import CRSSHRDP
import Foundation

public struct RDPUSBDevice: Identifiable, Sendable, Equatable {
    /// The port path identifies identical devices independently of the address USB assigns on each connection.
    public struct ID: Codable, Hashable, Sendable {
        public let vendor: UInt16
        public let product: UInt16
        public let bus: UInt8
        public let ports: [UInt8]

        public var label: String { String(format: "%04x:%04x", vendor, product) }
    }

    public let id: ID
    public let address: UInt8
    public let name: String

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
            return RDPUSBDevice(id: id, address: device.address, name: name.isEmpty ? "USB device" : name)
        }.sorted { ($0.id.bus, $0.address) < ($1.id.bus, $1.address) }
    }

    public static func selected(_ ids: Set<ID>, from connected: [RDPUSBDevice]) -> [RDPUSBDevice] {
        var remaining = ids
        return connected.filter { remaining.remove($0.id) != nil }
    }
}
