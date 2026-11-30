import Testing
@testable import RSSHKit

struct SFTPServerFolderTests {
    @Test func filesUsesVaultOrderAndSearchesAcrossFolders() {
        let home = ServerGroup(name: "Home")
        let empty = ServerGroup(name: "Empty")
        let first = Server(name: "Zebra", host: "first.example", username: "demo", groupID: home.id)
        let second = Server(name: "Alpha", host: "second.example", username: "demo", groupID: home.id)
        let root = Server(name: "Ungrouped", host: "root.example", username: "demo")
        var screen = Server(name: "Screen", host: "screen.example", username: "demo", groupID: home.id)
        screen.sshEnabled = false
        let vault = Vault(groups: [home, empty], servers: [first, root, screen, second])

        #expect(vault.groups == [home, empty])
        #expect(vault.servers(inGroup: home.id).count == 3)
        #expect(vault.sftpServers(inGroup: home.id) == [first, second])
        #expect(vault.sftpServers(inGroup: empty.id).isEmpty)
        #expect(vault.sftpServers(inGroup: nil) == [root])
        #expect(vault.searchSFTPServers("demo@second") == [second])
        #expect(vault.searchSFTPServers("screen").isEmpty)
    }
}
