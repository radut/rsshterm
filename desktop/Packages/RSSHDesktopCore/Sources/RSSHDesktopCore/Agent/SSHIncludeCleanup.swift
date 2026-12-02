import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Takes out of ~/.ssh/config the `Include <generated ssh_config>` line that earlier versions offered to add. The
/// generated file is now only for the app's own server tabs (`ssh -F`), so plain `ssh` in any terminal uses the
/// user's own config and agent again. Only the Include of the generated file goes (with the comment the app put
/// above it); any other path on the same Include line stays.
public enum SSHIncludeCleanup {
    /// The comments the Mac and the Linux app wrote above the line.
    static let comments: Set<String> = ["# rSshTerm: servers from the vault",
                                        "# Added by rSshTerm: vault servers as ssh hosts"]

    /// `text` without the Include of `configPath`; the same text when there is none.
    public static func removing(configPath: String, from text: String, home: String) -> String {
        let wanted = normalized(configPath, home: home)
        var lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            guard let kept = keptPaths(of: lines[index], without: wanted, home: home) else {
                index += 1
                continue
            }
            if !kept.isEmpty {
                lines[index] = "Include " + kept.joined(separator: " ")
                index += 1
                continue
            }
            lines.remove(at: index)
            if index > 0, comments.contains(lines[index - 1].trimmingCharacters(in: .whitespaces)) {
                lines.remove(at: index - 1)
                index -= 1
            }
            // The blank line the app put after its block, when the block was at the top.
            if index == 0, lines.count > 1, lines[0].trimmingCharacters(in: .whitespaces).isEmpty {
                lines.remove(at: 0)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Rewrites `<home>/.ssh/config` without the line (atomically, 0600, the old text kept once in
    /// `config.rsshterm-backup`). Returns whether the file changed; a missing file is left alone.
    @discardableResult
    public static func clean(home: String, configPath: String) throws -> Bool {
        let fm = FileManager.default
        let file = "\(home)/.ssh/config"
        guard fm.fileExists(atPath: file) else { return false }
        let current = try String(contentsOfFile: file, encoding: .utf8)
        let updated = removing(configPath: configPath, from: current, home: home)
        guard updated != current else { return false }
        let backup = file + ".rsshterm-backup"
        if !fm.fileExists(atPath: backup) {
            guard fm.createFile(atPath: backup, contents: Data(current.utf8), attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: backup]) }
        }
        let temporary = file + ".tmp-\(UUID().uuidString)"
        guard fm.createFile(atPath: temporary, contents: Data(updated.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary])
        }
        guard rename(temporary, file) == 0 else {
            let code = errno
            try? fm.removeItem(atPath: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return true
    }

    /// For an Include line naming `wanted`: the other paths on it, as written. Nil for any other line.
    private static func keptPaths(of line: String, without wanted: String, home: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let end = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }),
              trimmed[..<end].lowercased() == "include" else { return nil }
        let paths = trimmed[end...].drop { $0 == " " || $0 == "\t" || $0 == "=" }
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let kept = paths.filter { normalized($0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")), home: home) != wanted }
        return kept.count == paths.count ? nil : kept
    }

    private static func normalized(_ path: String, home: String) -> String {
        path.hasPrefix("~/") ? (home.hasSuffix("/") ? home : home + "/") + path.dropFirst(2) : path
    }
}
