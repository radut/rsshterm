import Foundation
import RSSHKit
import Testing
@testable import RSSHDesktopCore

@Suite struct FileManagerTargetTests {
    let here = "mac.local"
    let sv1 = Server(name: "sv1", host: "10.0.0.7", username: "root")
    let web = Server(name: "web", host: "web1.example.com", port: 2222, username: "deploy")

    private func target(_ pane: FileManagerTarget.Pane, servers: [Server]? = nil,
                        desktops: [RemoteDesktop] = [], context: SSHResolveContext? = nil) -> FileManagerTarget {
        FileManagerTarget.for(pane, servers: servers ?? [sv1, web], remoteDesktops: desktops, sshContext: context,
                              localHost: here)
    }

    // MARK: vault SSH pane

    @Test func sshPaneOpensTheServerOnTheRightAtItsFolder() {
        let t = target(.init(content: .ssh(serverID: sv1.id), osc7: "file://sv1/var/log"))
        #expect(t == FileManagerTarget(local: nil, remote: .server(sv1.id, user: nil, path: FilePath("/var/log"))))
    }

    @Test func sshPaneWithoutOSC7OpensTheLoginHome() {
        let t = target(.init(content: .ssh(serverID: sv1.id)))
        #expect(t.remote == .server(sv1.id, user: nil, path: nil))   // nil: the SFTP home of root, /root
    }

    @Test func sshPaneWithoutOSC7UsesTheFolderRsshdReports() {
        let t = target(.init(content: .ssh(serverID: sv1.id), daemonDirectory: "/srv/app"))
        #expect(t.remote == .server(sv1.id, user: nil, path: FilePath("/srv/app")))
        // The daemon owns the pane and its report takes precedence.
        let both = target(.init(content: .ssh(serverID: sv1.id), osc7: "file://sv1/etc", daemonDirectory: "/srv/app"))
        #expect(both.remote == .server(sv1.id, user: nil, path: FilePath("/srv/app")))
    }

    // MARK: local shell

    @Test func plainLocalShellOpensOnlyThisMacAtItsFolder() {
        let t = target(.init(content: .localShell(), osc7: "file://mac.local/Users/you/src"))
        #expect(t == FileManagerTarget(local: FilePath("/Users/you/src"), remote: .none))
        let dir = target(.init(content: .localShell(directory: "/tmp")))
        #expect(dir == FileManagerTarget(local: FilePath("/tmp"), remote: .none))
    }

    @Test func sshTypedInALocalShellMatchesTheVaultServerByAddress() {
        let t = target(.init(content: .localShell(), osc7: "file://mac.local/Users/you",
                             foreground: ["ssh", "root@10.0.0.7"], foregroundDirectory: "/Users/you"))
        #expect(t == FileManagerTarget(local: FilePath("/Users/you"), remote: .server(sv1.id, user: nil, path: nil)))
    }

    @Test func sshTypedWithAnotherUserKeepsTheServerButLogsInAsThatUser() {
        let t = target(.init(content: .localShell(), foreground: ["ssh", "admin@10.0.0.7"]))
        #expect(t.remote == .server(sv1.id, user: "admin", path: nil))
    }

    @Test func theServerWithTheSameUserWinsOverAnotherWithTheSameHost() {
        let other = Server(name: "sv1 admin", host: "10.0.0.7", username: "admin")
        let t = target(.init(content: .localShell(), foreground: ["ssh", "admin@10.0.0.7"]), servers: [sv1, other])
        #expect(t.remote == .server(other.id, user: nil, path: nil))
    }

    @Test func remoteOSC7GivesTheFolderOnTheServer() {
        let t = target(.init(content: .localShell(), osc7: "file://sv1/root/work", foreground: ["ssh", "sv1"],
                             foregroundDirectory: "/Users/you/src"))
        // "sv1" is the server's name; the remote folder goes right, the ssh process's folder left.
        #expect(t == FileManagerTarget(local: FilePath("/Users/you/src"),
                                       remote: .server(sv1.id, user: nil, path: FilePath("/root/work"))))
    }

    @Test func remoteOSC7AloneMatchesAServerByShortName() {
        let lan = Server(name: "Build box", host: "build.lan", username: "ci")
        let t = target(.init(content: .localShell(), osc7: "file://build/home/ci"), servers: [lan])
        #expect(t.remote == .server(lan.id, user: nil, path: FilePath("/home/ci")))
    }

    @Test func sshAliasFromTheConfigResolvesToTheVaultServer() {
        let config = SSHConfigHosts(text: "Host deploybox\n  HostName web1.example.com\n  User deploy\n  Port 2222\n")
        let context = SSHResolveContext(config: config, vault: [:])
        let t = target(.init(content: .localShell(), foreground: ["ssh", "deploybox"]), context: context)
        #expect(t.remote == .server(web.id, user: nil, path: nil))
    }

    @Test func quickConnectPaneCommandCountsAsSSH() {
        let t = target(.init(content: .localShell(command: ["/usr/bin/ssh", "-p", "2222", "-l", "deploy", "--",
                                                            "web1.example.com"])))
        #expect(t.remote == .server(web.id, user: nil, path: nil))
    }

    @Test func aHostNoVaultServerHasIsOpenedAsTyped() {
        let t = target(.init(content: .localShell(), foreground: ["ssh", "-p", "2200", "pi@192.168.50.9"]))
        #expect(t.remote == .host(user: "pi", host: "192.168.50.9", port: 2200, path: nil))
        let osc = target(.init(content: .localShell(), osc7: "file://nas/volume1"))
        #expect(osc.remote == .host(user: nil, host: "nas", port: nil, path: FilePath("/volume1")))
    }

    @Test func screenOnlyServersAreNotSSHTargets() {
        var screen = Server(name: "win", host: "10.0.0.9", username: "me")
        screen.sshEnabled = false
        let t = target(.init(content: .localShell(), foreground: ["ssh", "10.0.0.9"]), servers: [screen])
        #expect(t.remote == .host(user: nil, host: "10.0.0.9", port: nil, path: nil))
    }

    // MARK: remote desktop

    @Test func tunnelledScreenOfTheTunnelServerItselfUsesIt() {
        let d = RemoteDesktop(name: "sv1 desktop", kind: .rdp, host: "localhost", tunnelServerID: sv1.id)
        #expect(target(.init(content: .remoteDesktop(id: d.id)), desktops: [d]).remote == .server(sv1.id, user: nil, path: nil))
    }

    @Test func tunnelledScreenPrefersTunnelEvenWhenDestinationHasSSH() {
        let pc = Server(name: "pc", host: "10.0.0.20", username: "me")
        let d = RemoteDesktop(name: "pc", kind: .rdp, host: "10.0.0.20", tunnelServerID: sv1.id)
        #expect(target(.init(content: .remoteDesktop(id: d.id)), servers: [sv1, pc], desktops: [d]).remote
            == .server(sv1.id, user: nil, path: nil))
        #expect(target(.init(content: .remoteDesktop(id: d.id)), servers: [sv1], desktops: [d]).remote
            == .server(sv1.id, user: nil, path: nil))
    }

    @Test func directScreenUsesTheServerWithTheSameHostElseAsks() {
        let d = RemoteDesktop(name: "web", kind: .rdp, host: "WEB1.example.com")
        #expect(target(.init(content: .remoteDesktop(id: d.id)), desktops: [d]).remote == .server(web.id, user: nil, path: nil))
        let lone = RemoteDesktop(name: "kiosk", kind: .rdp, host: "10.9.9.9")
        #expect(target(.init(content: .remoteDesktop(id: lone.id)), desktops: [lone]).remote == .pickServer)
    }

    @Test func aScreenThatIsAServersServiceUsesThatServer() {
        let d = RemoteDesktop(name: "sv1", kind: .rdp, host: "10.0.0.7", serverID: sv1.id)
        #expect(target(.init(content: .remoteDesktop(id: d.id)), desktops: [d]).remote == .server(sv1.id, user: nil, path: nil))
    }

    @Test func anUnknownScreenAsks() {
        #expect(target(.init(content: .remoteDesktop(id: UUID()))).remote == .pickServer)
    }

    // MARK: helpers

    @Test func shortNamesNeverMatchAddresses() {
        #expect(FileManagerTarget.sameShortName("sv1", "sv1.lan"))
        #expect(!FileManagerTarget.sameShortName("10", "10.0.0.1"))
        #expect(!FileManagerTarget.sameShortName("sv", "sv1.lan"))
    }
}
