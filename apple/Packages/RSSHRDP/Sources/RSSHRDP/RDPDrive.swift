import Foundation

/// A directory explicitly added to this RDP session as a redirected drive.
public struct RDPDrive: Sendable, Equatable {
    public let name: String
    public let url: URL
    public let securityScoped: Bool

    public init(name: String, url: URL, securityScoped: Bool = false) {
        self.name = name
        self.url = url
        self.securityScoped = securityScoped
    }

    public static func isValidName(_ name: String) -> Bool {
        let bytes = name.utf8
        return (1...8).contains(bytes.count) && bytes.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
