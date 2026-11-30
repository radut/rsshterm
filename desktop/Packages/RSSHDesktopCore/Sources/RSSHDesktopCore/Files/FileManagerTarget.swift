import Foundation
import RSSHKit

/// Where "Open File Manager Here" (and an RDP screen's Files button) opens the two-pane file manager: the LEFT pane
/// on this computer (the local shell's folder when known, else home), the RIGHT pane on the server the pane is
/// connected to, at the folder its shell last reported.
///
/// - an SSH pane of the vault: that server, at its rsshd pane folder (else OSC 7, else the login
///   user's home);
/// - a local shell running `ssh user@host` (seen as its foreground process, its command, or an OSC 7 from another
///   host): the vault server with that host (by address, name or ssh alias; the one with the same user first; with
///   another user, that server's settings logged in as the typed user); no vault server: that host and user as typed;
/// - a remote desktop: the SSH tunnel server, else a vault SSH server with the screen's host, else a server picker;
/// - a plain local shell: only this computer.
public struct FileManagerTarget: Equatable, Sendable {
    public enum Remote: Equatable, Sendable {
        /// Only this computer (the right pane shows it too, as before).
        case none
        /// A vault server; `user` set: log in as that user instead of the server's own.
        case server(UUID, user: String?, path: FilePath?)
        /// A host typed in a local shell that no vault server has.
        case host(user: String?, host: String, port: Int?, path: FilePath?)
        /// A screen with no SSH server known for its machine: the user picks one.
        case pickServer
    }

    /// The left pane's folder on this computer; nil: home.
    public var local: FilePath?
    public var remote: Remote

    public init(local: FilePath? = nil, remote: Remote) {
        self.local = local
        self.remote = remote
    }

    /// What is known about the pane.
    public struct Pane: Sendable {
        public var content: PaneContent
        /// The last OSC 7 payload (`file://host/path`).
        public var osc7: String?
        /// The local PTY's foreground process (argv) and its folder, for local panes.
        public var foreground: [String]?
        public var foregroundDirectory: String?
        /// rsshd's folder of the session's foreground job, when rsshd reports one.
        public var daemonDirectory: String?

        public init(content: PaneContent, osc7: String? = nil, foreground: [String]? = nil,
                    foregroundDirectory: String? = nil, daemonDirectory: String? = nil) {
            self.content = content
            self.osc7 = osc7
            self.foreground = foreground
            self.foregroundDirectory = foregroundDirectory
            self.daemonDirectory = daemonDirectory
        }
    }

    public static func `for`(_ pane: Pane, servers: [Server], remoteDesktops: [RemoteDesktop] = [],
                             sshContext: SSHResolveContext? = nil,
                             localHost: String = ProcessInfo.processInfo.hostName) -> FileManagerTarget {
        let osc7 = pane.osc7.flatMap { ShellDirectory.parse(osc7: $0) }
        let daemonPath = UploadDirectoryResolver.reportedDirectory(rsshd: pane.daemonDirectory, osc7: nil)
            .map { FilePath($0.path) }
        switch pane.content {
        case .ssh(let id):
            return FileManagerTarget(remote: .server(id, user: nil, path: UploadDirectoryResolver.reportedDirectory(rsshd: pane.daemonDirectory, osc7: pane.osc7)
                .map { FilePath($0.path) }))
        case .remoteDesktop(let id):
            guard let desktop = remoteDesktops.first(where: { $0.id == id }) else { return FileManagerTarget(remote: .pickServer) }
            return FileManagerTarget(remote: screenServer(desktop, servers: servers).map { .server($0, user: nil, path: nil) }
                                         ?? .pickServer)
        case .localShell(let command, let directory):
            let remoteDir = osc7.flatMap { $0.isLocal(localHostName: localHost) ? nil : $0 }
            let localDir = osc7.flatMap { $0.isLocal(localHostName: localHost) ? $0.path : nil }
                ?? pane.foregroundDirectory.map { FilePath($0) } ?? directory.map { FilePath($0) }
            // ssh as the foreground process, else as the pane's own command (Quick Connect).
            let ssh = pane.foreground.flatMap(SSHCommandLine.parse) ?? command.flatMap(SSHCommandLine.parse)
            let context = sshContext ?? SSHResolveContext(config: SSHConfigHosts(text: ""), vault: [:])
            let path = daemonPath ?? remoteDir?.path
            if let ssh {
                let resolved = ssh.resolved(config: context.config, vault: context.vault)
                let names = [resolved.host, ssh.destination, resolved.alias, resolved.server].compactMap { $0 }
                if let match = match(names: names, user: resolved.user, port: resolved.port, servers: servers) {
                    return FileManagerTarget(local: localDir, remote: .server(match.id, user: match.user, path: path))
                }
                return FileManagerTarget(local: localDir, remote: .host(user: resolved.user, host: resolved.host,
                                                                        port: resolved.port, path: path))
            }
            if let remoteDir {
                // The shell reported another host but nothing says how it got there: only a vault server is used.
                if let match = match(names: [remoteDir.host], user: nil, port: nil, servers: servers) {
                    return FileManagerTarget(local: localDir, remote: .server(match.id, user: nil, path: remoteDir.path))
                }
                return FileManagerTarget(local: localDir, remote: .host(user: nil, host: remoteDir.host, port: nil,
                                                                        path: remoteDir.path))
            }
            return FileManagerTarget(local: localDir, remote: .none)
        }
    }

    // MARK: matching

    /// The vault SSH server for `names` (a host as typed or resolved, an alias, a server name): same address or
    /// name, ignoring case; a short name matches the first label of a full one. Of several, the one with `user`
    /// (then `port`) first; when none has `user`, the first is used logged in as `user`.
    static func match(names: [String], user: String?, port: Int?, servers: [Server]) -> (id: UUID, user: String?)? {
        let wanted = Set(names.map(normalised).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return nil }
        let candidates = servers.filter { server in
            server.sshEnabled && (wanted.contains(normalised(server.host)) || wanted.contains(normalised(server.name))
                || wanted.contains { sameShortName($0, normalised(server.host)) })
        }
        guard !candidates.isEmpty else { return nil }
        let byPort = candidates.sorted { a, b in (port.map { a.port == $0 } ?? false) && !(port.map { b.port == $0 } ?? false) }
        if let user, !user.isEmpty {
            if let same = byPort.first(where: { $0.username == user }) { return (same.id, nil) }
            return (byPort[0].id, user)
        }
        return (byPort[0].id, nil)
    }

    /// The SSH server of the machine a screen shows.
    static func screenServer(_ desktop: RemoteDesktop, servers: [Server]) -> UUID? {
        func ssh(_ id: UUID?) -> Server? { id.flatMap { id in servers.first { $0.id == id && $0.sshEnabled } } }
        if desktop.isTunnelled, let tunnel = ssh(desktop.tunnelServerID) { return tunnel.id }
        let host = normalised(desktop.host)
        if let own = ssh(desktop.serverID), normalised(own.host) == host { return own.id }
        return servers.first { $0.sshEnabled && normalised($0.host) == host }?.id
    }

    static func normalised(_ name: String) -> String {
        var n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if n.hasPrefix("["), n.hasSuffix("]") { n = String(n.dropFirst().dropLast()) }
        if n.hasSuffix(".") { n.removeLast() }
        return n
    }

    /// "sv1" and "sv1.lan" (never for addresses: "10" is not 10.0.0.1).
    static func sameShortName(_ a: String, _ b: String) -> Bool {
        guard a != b, !isAddress(a), !isAddress(b) else { return false }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return !short.contains(".") && long.hasPrefix(short + ".")
    }

    static func isAddress(_ s: String) -> Bool {
        s.contains(":") || (!s.isEmpty && s.allSatisfy { $0.isNumber || $0 == "." })
    }
}
