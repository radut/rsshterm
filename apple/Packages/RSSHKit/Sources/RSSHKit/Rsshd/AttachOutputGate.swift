import Foundation

/// Hides what a login shell prints between opening and running the typed `exec rsshd attach` (prompt, the echoed
/// command, a motd): output is held until tmux or screen switch to the alternate screen, which both do first
/// thing on attach. The app opens the gate itself after a timeout, so an error ("rsshd: not found") still shows.
public struct AttachOutputGate: Sendable {
    /// ESC [ ? 1049 h, and the older 47 / 1047 forms some terminfo entries use.
    static let markers: [[UInt8]] = ["\u{1b}[?1049h", "\u{1b}[?1047h", "\u{1b}[?47h"].map { Array($0.utf8) }

    private var held: [UInt8] = []
    private let limit: Int
    public private(set) var isOpen = false

    public init(limit: Int = 256 * 1024) { self.limit = limit }

    /// What may reach the terminal now.
    public mutating func feed(_ bytes: [UInt8]) -> [UInt8] {
        if isOpen { return bytes }
        held += bytes
        if let start = Self.markerStart(in: held) {
            isOpen = true
            let passed = Array(held[start...])
            held = []
            return passed
        }
        return held.count > limit ? open() : []
    }

    /// Opens the gate and returns everything held.
    public mutating func open() -> [UInt8] {
        isOpen = true
        defer { held = [] }
        return held
    }

    private static func markerStart(in bytes: [UInt8]) -> Int? {
        markers.compactMap { marker in
            bytes.indices.first { i in
                i + marker.count <= bytes.count && bytes[i..<(i + marker.count)].elementsEqual(marker)
            }
        }.min()
    }
}

/// Watches what the login shell prints after the typed `exec rsshd attach <id>` for rsshd's refusal
/// (`rsshd: no session "<id>"`, cmd/rsshd attach): the session went away between `status` and the attach, so the
/// shell ends at once. Such a tab has to say "The session on the server ended" instead of reconnecting, which
/// would only be refused again. Only output before tmux or screen draws counts; a session's own output never does.
public struct AttachRefusal: Sendable {
    public let sessionID: String
    private let needle: [UInt8]
    private var window: [UInt8] = []
    public private(set) var attached = false
    public private(set) var refused = false

    public init(sessionID: String) {
        self.sessionID = sessionID
        needle = Array(Self.message(for: sessionID).utf8)
    }

    /// What `rsshd attach` prints to stderr for a session it does not have.
    public static func message(for id: String) -> String { "rsshd: no session \"\(id)\"" }

    public mutating func feed(_ bytes: [UInt8]) {
        guard !attached, !refused else { return }
        window += bytes
        if AttachOutputGate.markers.contains(where: { Self.find($0, in: window) }) {
            attached = true
            window = []
            return
        }
        if Self.find(needle, in: window) {
            refused = true
            window = []
            return
        }
        // Keep only what a needle split across chunks still needs.
        let keep = max(needle.count, 8) - 1
        if window.count > keep { window.removeFirst(window.count - keep) }
    }

    private static func find(_ needle: [UInt8], in bytes: [UInt8]) -> Bool {
        guard bytes.count >= needle.count else { return false }
        return (0...(bytes.count - needle.count)).contains { i in bytes[i..<(i + needle.count)].elementsEqual(needle) }
    }
}
