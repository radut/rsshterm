import Citadel
import Crypto
import Foundation
import RSSHKit
import RSSHTunnel
import Testing
@testable import RSSHRDP

/// RDPSession through the SSH tunnel to xrdp (RDP=1 apple/Packages/RSSHRemoteDesktop/test/integration.sh).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RSSH_RD_IT_RDP_HOST"] != nil,
                "needs RDP=1 test/integration.sh"), .serialized)
struct RDPIntegrationTests {
    let env = ProcessInfo.processInfo.environment

    func tunnel() async throws -> (SSHClient, LocalPortForwarder) {
        let pem = try String(contentsOfFile: try #require(env["RSSH_RD_IT_SSH_KEY"]), encoding: .utf8)
        let client = try await SSHClient.connect(
            host: try #require(env["RSSH_RD_IT_SSH_HOST"]), port: Int(env["RSSH_RD_IT_SSH_PORT"] ?? "22") ?? 22,
            authenticationMethod: .ed25519(username: try #require(env["RSSH_RD_IT_SSH_USER"]),
                                           privateKey: try Curve25519.Signing.PrivateKey(sshEd25519: pem)),
            hostKeyValidator: .acceptAnything(), reconnect: .never)
        let forwarder = try await LocalPortForwarder.start(
            opener: CitadelForwardOpener(client: client), targetHost: try #require(env["RSSH_RD_IT_RDP_HOST"]),
            targetPort: Int(env["RSSH_RD_IT_RDP_PORT"] ?? "3389") ?? 3389, acceptLimit: 1)
        return (client, forwarder)
    }

    var login: RemoteDesktopLogin {
        RemoteDesktopLogin(username: env["RSSH_RD_IT_RDP_USER"], password: env["RSSH_RD_IT_RDP_PASSWORD"] ?? "")
    }

    /// Events until `stop` or `seconds`; on a timeout, what arrived until then.
    func collect(_ session: RDPSession, seconds: Double = 25,
                 until stop: @escaping @Sendable ([RDPSessionEvent]) -> Bool) async -> [RDPSessionEvent] {
        let seen = Seen()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in session.events {
                    if stop(await seen.append(event)) { return }
                }
            }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            await group.next()
            group.cancelAll()
        }
        return await seen.events
    }

    actor Seen {
        var events: [RDPSessionEvent] = []
        func append(_ e: RDPSessionEvent) -> [RDPSessionEvent] { events.append(e); return events }
    }

    static func painted(_ seen: [RDPSessionEvent]) -> Bool {
        seen.contains { if case .connected = $0 { true } else { false } }
            && seen.contains { if case .updated = $0 { true } else { false } }
    }

    /// The certificate xrdp presents (TOFU step one): reported and refused.
    func firstFingerprint() async throws -> String {
        let (client, forwarder) = try await tunnel()
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: nil)
        session.connect()
        let events = await collect(session) { $0.contains { if case .disconnected = $0 { true } else { false } } }
        await forwarder.close()
        try await client.close()
        let fp = events.compactMap { e -> String? in
            if case .certificateNeedsTrust(let fp, _, .askToTrust) = e { fp } else { nil }
        }.first
        return try #require(fp, "events: \(events)")
    }

    @Test func unpinnedCertificateIsReportedAndRefusedThenThePinConnects() async throws {
        let fingerprint = try await firstFingerprint()
        #expect(!fingerprint.isEmpty)

        let (client, forwarder) = try await tunnel()
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: fingerprint,
                                 options: { var o = RDPSession.Options(); o.width = 1024; o.height = 768; return o }())
        session.connect()
        let events = await collect(session) { Self.painted($0) }
        try await Task.sleep(for: .seconds(2))   // let the session draw its window
        #expect(events.contains(.connected(width: 1024, height: 768)),
                "events: \(events.filter { if case .updated = $0 { false } else { true } })")
        let varied = session.withFramebuffer { buffer, width, height, rowBytes -> Bool in
            guard let buffer, width > 0 else { return false }
            let first = buffer.load(fromByteOffset: 0, as: UInt32.self)
            for y in stride(from: 0, to: height, by: 7) {
                for x in stride(from: 0, to: width, by: 13) where buffer.load(fromByteOffset: y * rowBytes + x * 4, as: UInt32.self) != first {
                    return true
                }
            }
            return false
        }
        #expect(varied)
        session.disconnect()
        await forwarder.close()
        try await client.close()
    }

    /// The phone turned: display control resizes the running desktop (portrait here) without reconnecting.
    @Test func theRunningDesktopResizesThroughDisplayControl() async throws {
        let fingerprint = try await firstFingerprint()
        let (client, forwarder) = try await tunnel()
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: fingerprint,
                                 options: { var o = RDPSession.Options(); o.width = 1024; o.height = 768; return o }())
        session.connect()
        // One consumer for the whole test: cancelling a collect ends the event stream.
        let resizer = Task {
            for _ in 0..<80 where !session.canResizeLive { try await Task.sleep(for: .milliseconds(250)) }
            guard session.canResizeLive else { return false }
            session.resize(width: 768, height: 1024)
            return true
        }
        let events = await collect(session, seconds: 40) { $0.contains(.connected(width: 768, height: 1024)) }
        #expect(try await resizer.value, "xrdp opened no display control channel")
        #expect(events.contains(.connected(width: 1024, height: 768)))
        // xrdp opens display control but does not resize a FreeRDP 3 client: 0.9 (this rig, Ubuntu 24.04) sends
        // updates before the reactivation's sync and FreeRDP (3.5 and 3.33 alike) ends the session; 0.10 (Debian
        // 13) never answers. The app then connects again at the new size (RemoteDesktopConnection.requestSize).
        // Windows resizes live. Passes as soon as the rig's xrdp does.
        withKnownIssue("xrdp does not resize a FreeRDP 3 session", isIntermittent: true) {
            #expect(events.contains(.connected(width: 768, height: 1024)),
                    "events: \(events.filter { if case .updated = $0 { false } else { true } })")
        }
        session.disconnect()
        await forwarder.close()
        try await client.close()
    }

    /// The server's pointer shape (xrdp sends its pointer on connect) reaches the session as an RGBA cursor, and
    /// the Low bandwidth quality still draws.
    @Test func thePointerShapeArrivesAtLowBandwidth() async throws {
        let fingerprint = try await firstFingerprint()
        let (client, forwarder) = try await tunnel()
        var options = RDPSession.Options()
        options.quality = RDPQualityProfile(.lowBandwidth)
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: fingerprint, options: options)
        session.connect()
        let events = await collect(session) { seen in
            Self.painted(seen) && (session.cursor.map { !$0.isHidden } ?? false)
        }
        #expect(Self.painted(events))
        let cursor = try #require(session.cursor, "no pointer shape; events: \(events.prefix(5))")
        #expect(!cursor.isHidden)
        #expect(cursor.width > 1 && cursor.height > 1)
        #expect((0..<cursor.height).contains { y in (0..<cursor.width).contains { cursor.alpha(x: $0, y: y) > 0 } })
        #expect(session.codec != "—")
        session.disconnect()
        await forwarder.close()
        try await client.close()
    }

    @Test func freeRDPKeepsNoCertificateStoreOfItsOwn() throws {
        // Every certificate is accepted for one session only (2): the vault pin is the only store.
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let store = home.appendingPathComponent(".config/freerdp")
        let files = (FileManager.default.enumerator(atPath: store.path)?.allObjects as? [String]) ?? []
        #expect(files.filter { $0.contains("known_hosts") || $0.hasSuffix(".pem") }.isEmpty, "found \(files)")
    }

    @Test func aChangedCertificateIsRefused() async throws {
        let (client, forwarder) = try await tunnel()
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: "00:11:22")
        session.connect()
        let events = await collect(session) { $0.contains { if case .disconnected = $0 { true } else { false } } }
        #expect(events.contains { if case .certificateNeedsTrust(_, _, .changed(expected: "00:11:22")) = $0 { true } else { false } })
        #expect(!events.contains { if case .connected = $0 { true } else { false } })
        await forwarder.close()
        try await client.close()
    }

    @Test func clipboardTextArrivesFromTheServer() async throws {
        let fingerprint = try await firstFingerprint()
        let (client, forwarder) = try await tunnel()
        var options = RDPSession.Options()
        options.clipboard = true
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: fingerprint, options: options)
        session.connect()
        session.setLocalClipboard("from the device")
        let events = await collect(session, seconds: 30) { seen in
            seen.contains { if case .remoteClipboard = $0 { true } else { false } }
        }
        #expect(events.contains(.remoteClipboard("rSshTerm clipboard test")), "events: \(events.filter { if case .updated = $0 { false } else { true } })")
        session.disconnect()
        await forwarder.close()
        try await client.close()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RSSH_RD_IT_RDP_FILES"] == "1",
                   "requires the xrdp FUSE test rig"))
    func filesTravelBothWaysThroughTheClipboard() async throws {
        let fingerprint = try await firstFingerprint()
        let (client, forwarder) = try await tunnel()
        var options = RDPSession.Options()
        options.clipboard = true
        options.fileClipboard = true
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: fingerprint, options: options)
        defer { session.disconnect() }
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let payload = Data((0..<600_000).map { UInt8(truncatingIfNeeded: ($0 >> 13) ^ $0) })
        let source = root.appendingPathComponent("client.txt")
        try payload.write(to: source)
        session.connect()
        let ready = await collect(session) { Self.painted($0) }
        #expect(Self.painted(ready))
        try await Task.sleep(for: .seconds(2))
        session.type("touch ~/.file-clipboard-test; sleep 3; echo clipboard-ready\n")
        try await Task.sleep(for: .seconds(4))

        try session.setLocalClipboardFiles([source])
        try await Task.sleep(for: .seconds(1))
        session.type(#"""
        f=$(xclip -selection clipboard -t text/uri-list -o | head -1 | tr -d "\r" | sed "s|^file://||"); mkdir -p ~/clip-return; cp "$f" ~/clip-return/echo.txt && printf "file://%s/clip-return/echo.txt\r\n" "$HOME" | xclip -selection clipboard -t text/uri-list
        """# + "\n")

        let offer = await withTaskGroup(of: RDPRemoteFileOffer?.self) { group in
            group.addTask {
                for await offer in session.remoteFileOffers {
                    if let offer { return offer }
                }
                return nil
            }
            group.addTask { try? await Task.sleep(for: .seconds(30)); return nil }
            let value = await group.next() ?? nil
            group.cancelAll()
            return value
        }
        let received = try await #require(offer).paste(using: session, into: root)
        let actual = try Data(contentsOf: received.appendingPathComponent("echo.txt"))
        #expect(actual.count == payload.count)
        #expect(actual.first == payload.first)
        #expect(actual == payload)
        session.disconnect()
        await forwarder.close()
        try await client.close()
    }

    #if os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RSSH_RD_IT_RDP_FILES"] == "1",
                   "requires the xrdp FUSE test rig"))
    func selectedFolderMountsOnXrdpAndCanBeReadAndWritten() async throws {
        let fingerprint = try await firstFingerprint()
        let (client, forwarder) = try await tunnel()
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let contents = Data("Shared from the Mac\n".utf8)
        try contents.write(to: directory.appendingPathComponent("input.txt"))
        var options = RDPSession.Options()
        options.drives = [RDPDrive(name: "Demo", url: directory)]
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: fingerprint, options: options)
        defer { session.disconnect() }
        session.connect()
        let ready = await collect(session) { Self.painted($0) }
        #expect(Self.painted(ready))
        try await Task.sleep(for: .seconds(3))
        session.type("cp ~/thinclient_drives/Demo/input.txt ~/thinclient_drives/Demo/output.txt\n")

        let output = directory.appendingPathComponent("output.txt")
        for _ in 0..<30 {
            if (try? Data(contentsOf: output)) == contents { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect((try? Data(contentsOf: output)) == contents)
        session.disconnect()
        await forwarder.close()
        try await client.close()
    }
    #endif

    @Test func typingChangesTheScreen() async throws {
        let fingerprint = try await firstFingerprint()
        let (client, forwarder) = try await tunnel()
        let session = RDPSession(port: forwarder.localPort, login: login, pinnedCertificate: fingerprint)
        session.connect()
        _ = await collect(session) { Self.painted($0) }
        try await Task.sleep(for: .seconds(2))
        let before = session.withFramebuffer { buffer, _, _, _ in buffer.map { Data($0) } }
        session.type("echo typed-through-rdp\n")
        _ = await collect(session, seconds: 5) { $0.contains { if case .updated = $0 { true } else { false } } }
        try await Task.sleep(for: .seconds(1))
        let after = session.withFramebuffer { buffer, _, _, _ in buffer.map { Data($0) } }
        #expect(before != nil && after != nil && before != after)
        session.disconnect()
        await forwarder.close()
        try await client.close()
    }
}
