import Foundation
import Testing
@testable import RSSHDesktopCore

struct SSHIncludeCleanupTests {
    let home = "/home/u"
    let generated = "/home/u/.config/rssh/ssh_config"

    @Test func removesTheMacBlockAtTheTop() {
        let text = "# rSshTerm: servers from the vault\nInclude ~/.config/rssh/ssh_config\n\nHost a\n    User x\n"
        #expect(SSHIncludeCleanup.removing(configPath: generated, from: text, home: home) == "Host a\n    User x\n")
    }

    @Test func removesTheLinuxBlockAtTheTop() {
        let text = "# Added by rSshTerm: vault servers as ssh hosts\nInclude ~/.config/rssh/ssh_config\n\nHost a\n"
        #expect(SSHIncludeCleanup.removing(configPath: generated, from: text, home: home) == "Host a\n")
    }

    @Test func removesAnAbsoluteOrQuotedOrMisplacedLine() {
        let text = "Host a\n    User x\nInclude \"/home/u/.config/rssh/ssh_config\"\nHost b\n"
        #expect(SSHIncludeCleanup.removing(configPath: generated, from: text, home: home) == "Host a\n    User x\nHost b\n")
    }

    @Test func keepsOtherPathsOnTheSameLine() {
        let text = "Include ~/.ssh/work ~/.config/rssh/ssh_config\nHost a\n"
        #expect(SSHIncludeCleanup.removing(configPath: generated, from: text, home: home) == "Include ~/.ssh/work\nHost a\n")
    }

    @Test func leavesEverythingElse() {
        let text = "# my notes\nInclude ~/.ssh/other\n\nHost a\n"
        #expect(SSHIncludeCleanup.removing(configPath: generated, from: text, home: home) == text)
    }

    @Test func cleansTheFileWithABackup() throws {
        let dir = try TempDir()
        defer { dir.cleanup() }
        let ssh = "\(dir.path)/.ssh"
        try FileManager.default.createDirectory(atPath: ssh, withIntermediateDirectories: true)
        let original = "# rSshTerm: servers from the vault\nInclude ~/.config/rssh/ssh_config\n\nHost a\n"
        try original.write(toFile: "\(ssh)/config", atomically: true, encoding: .utf8)
        let config = "\(dir.path)/.config/rssh/ssh_config"
        #expect(try SSHIncludeCleanup.clean(home: dir.path, configPath: config))
        #expect(try String(contentsOfFile: "\(ssh)/config", encoding: .utf8) == "Host a\n")
        #expect(try String(contentsOfFile: "\(ssh)/config.rsshterm-backup", encoding: .utf8) == original)
        var info = stat()
        #expect(stat("\(ssh)/config", &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(try !SSHIncludeCleanup.clean(home: dir.path, configPath: config)) // nothing left to take out
    }

    @Test func missingFileIsLeftAlone() throws {
        let dir = try TempDir()
        defer { dir.cleanup() }
        #expect(try !SSHIncludeCleanup.clean(home: dir.path, configPath: generated))
        #expect(!FileManager.default.fileExists(atPath: "\(dir.path)/.ssh/config"))
    }
}
