import Testing
@testable import RSSHKit

@Suite("AttachRefusal")
struct AttachRefusalTests {
    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    @Test("rsshd's no-session refusal after the typed attach is seen")
    func refusalSeen() {
        var watch = AttachRefusal(sessionID: "90614c88")
        watch.feed(bytes("ubuntu@host:~$  exec sh -c 'PATH=$HOME/.local/bin:$PATH; exec rsshd attach 90614c88'\r\n"))
        #expect(!watch.refused)
        watch.feed(bytes("rsshd: no session \"90614c88\"\r\n"))
        #expect(watch.refused)
        #expect(!watch.attached)
    }

    @Test("a refusal split across chunks is still seen")
    func splitAcrossChunks() {
        var watch = AttachRefusal(sessionID: "364f35b8")
        for chunk in ["rsshd: no ses", "sion \"364f", "35b8\"\r\n"] { watch.feed(bytes(chunk)) }
        #expect(watch.refused)
    }

    @Test("the typed command line alone is not a refusal")
    func echoedCommandIsNot() {
        var watch = AttachRefusal(sessionID: "90614c88")
        watch.feed(bytes(" exec sh -c 'PATH=/usr/bin; exec rsshd attach 90614c88'\r\n"))
        #expect(!watch.refused)
    }

    @Test("another session's refusal does not count")
    func otherID() {
        var watch = AttachRefusal(sessionID: "90614c88")
        watch.feed(bytes("rsshd: no session \"364f35b8\"\r\n"))
        #expect(!watch.refused)
    }

    @Test("once tmux draws, the session's own output never counts")
    func afterAttach() {
        var watch = AttachRefusal(sessionID: "90614c88")
        watch.feed(bytes("\u{1b}[?1049h\u{1b}[H"))
        #expect(watch.attached)
        watch.feed(bytes("$ echo 'rsshd: no session \"90614c88\"'\r\nrsshd: no session \"90614c88\"\r\n"))
        #expect(!watch.refused)
    }

    @Test("the message matches what rsshd attach prints")
    func message() {
        #expect(AttachRefusal.message(for: "0badcafe") == "rsshd: no session \"0badcafe\"")
    }
}
