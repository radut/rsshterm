import Testing
@testable import RSSHRDP

struct RDPUSBDeviceTests {
    @Test func selectsOnlyAttachedDevicesAtTheApprovedPorts() {
        let approved = RDPUSBDevice.ID(vendor: 0x1234, product: 0x5678, bus: 2, ports: [1, 3])
        let other = RDPUSBDevice.ID(vendor: 0x1234, product: 0x5678, bus: 2, ports: [1, 4])
        let unplugged = RDPUSBDevice.ID(vendor: 0xabcd, product: 0x1314, bus: 2, ports: [9])
        let selected = RDPUSBDevice(id: approved, address: 13, name: "Sample device")
        let neighbour = RDPUSBDevice(id: other, address: 12, name: "Sample device")
        #expect(RDPUSBDevice.selected([], from: [neighbour, selected]).isEmpty)
        #expect(RDPUSBDevice.selected([approved, unplugged], from: [neighbour, selected]) == [selected])
        #expect(approved.label == "1234:5678")
    }
}
