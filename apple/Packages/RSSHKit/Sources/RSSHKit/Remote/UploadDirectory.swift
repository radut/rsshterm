import Foundation

/// The commands an upload needs on the server: run a command over its own channel, and the home directory.
public protocol RemoteShell: Sendable {
    /// Runs `command` on a new exec channel of the session's connection and returns its standard output.
    func run(_ command: String) async throws -> String
    /// The login directory (SFTP realpath of ".").
    func homeDirectory() async throws -> String
}

/// Where an upload goes, and how that folder was found (the upload sheet says which).
public struct UploadDirectory: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// The shell reported it with OSC 7.
        case reported
        /// The foreground pane reported by rsshd.
        case rsshd
        /// Read from the shell's process on the server.
        case probed
        /// Nothing better known: the home directory.
        case home
    }

    public var path: String
    public var source: Source

    public init(path: String, source: Source) {
        self.path = path
        self.source = source
    }
}

/// Picks the upload folder: the shell's current directory, never `$HOME` while that can be found.
/// Prefer rsshd's pane, then OSC 7, the shell process behind the PTY, and the login directory.
public enum UploadDirectoryResolver {
    public static func reportedDirectory(rsshd: String?, osc7: String?) -> UploadDirectory? {
        if let rsshd, RemotePath.isUsableDirectory(rsshd) { return UploadDirectory(path: rsshd, source: .rsshd) }
        return RemotePath.directory(fromOSC7: osc7).map { UploadDirectory(path: $0, source: .reported) }
    }

    public static func resolve(reported: String?, marker: String, shell: any RemoteShell,
                               rsshd: (@Sendable () async -> String?)? = nil) async -> UploadDirectory? {
        if let directory = reportedDirectory(rsshd: await rsshd?(), osc7: reported) { return directory }
        if let script = ShellProbe.script(marker: marker), let output = try? await shell.run(script),
           let path = ShellProbe.directory(fromOutput: output), RemotePath.isUsableDirectory(path) {
            return UploadDirectory(path: path, source: .probed)
        }
        if let home = try? await shell.homeDirectory(), RemotePath.isUsableDirectory(home) { return UploadDirectory(path: home, source: .home) }
        return nil
    }
}
