<p align="center"><img src="https://radut.github.io/rsshterm/media/icon.png" width="128" alt="rSshTerm icon"></p>
<h1 align="center">rSshTerm</h1>
<p align="center">
  <b>The SSH terminal that keeps your keys in one vault and your sessions on the server.</b><br>
  One app for Mac, iPhone, iPad and Linux, built from the same Swift code and opening the same encrypted vault.
  Start a shell on the phone and pick it up at the desk: rSshD keeps it running on the server.
</p>
<p align="center">
  <a href="https://github.com/radut/rsshterm/releases/download/desktop-v1.0.7/rsshterm_1.0.7_macos_universal.dmg"><b>Download for Mac</b></a> ·
  <a href="https://apps.apple.com/app/id6838664455"><b>iPhone &amp; iPad (App Store)</b></a> ·
  <a href="https://github.com/radut/rsshterm/releases/download/desktop-v1.0.8/rsshterm_1.0.8_amd64.deb"><b>Linux .deb</b></a> ·
  <a href="https://github.com/radut/rsshterm/releases/download/desktop-v1.0.8/rsshterm_1.0.8_linux_amd64.AppImage"><b>AppImage</b></a> ·
  <a href="#linux">install.sh</a> ·
  <a href="#linux">apt</a> ·
  <a href="#rsshd-on-your-servers">rSshD</a><br>
  <a href="https://radut.github.io/rsshterm/">Website</a> ·
  <a href="#keyboard">Keyboard</a> ·
  <a href="#install">Install</a> ·
  <a href="#faq">FAQ</a>
</p>
<p align="center">macOS 15, iOS and iPadOS 18, Ubuntu 24.04 (or any distro with glibc 2.39 for the AppImage) or newer</p>

<p align="center">
  <img src="https://radut.github.io/rsshterm/media/ios-keyboard.gif" width="200" alt="Terminal with the on-screen keyboard: key row pages (F-keys, symbols, navigation), sticky Ctrl, chips">
  <img src="https://radut.github.io/rsshterm/media/ios-files.gif" width="200" alt="Files: browser, the session's folder, two-pane Commander">
  <img src="https://radut.github.io/rsshterm/media/mac-settings.png" width="381" alt="Mac: Settings for the terminal, the vault and SSH">
</p>

## Features

- **One vault, every device.** Passwords, keys and servers live in one AES-256-GCM vault. Each device opens it with
  its own key (Keychain, Secret Service); iCloud Keychain carries it to your other Apple devices, and a master
  password lets a brand-new laptop in once. Face ID / Touch ID guards it after that.
- **Sessions that wait for you.** rSshD on the server keeps every shell in tmux or screen. Close the app, lose the
  train's Wi-Fi, switch phones: you come back to the same screen, with idle and hard timeouts you choose.
- **A keyboard made for shells.** An extra key row with pages (symbols, navigation, F1–F16), a chip bar, sticky
  Ctrl/Alt, hold-to-repeat arrows and word editing that works the way a Mac or a Linux shell expects.
- **Files without a second app.** Browse any server over SFTP from inside its session, or open a two-pane Commander
  between the phone, the Files app, S3 and any server, with a transfer queue.
- **On the desktop: a real terminal.** Tabs, splits, broadcast input, a jump switcher and host search. `ssh web1` in
  any local tab just works: the built-in agent serves the vault's keys and writes the matching `ssh_config`.

### Terminal and keyboard (iOS)

<table><tr>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-terminal-jb.png" alt="Terminal with JetBrains Mono ligatures and Nerd Font icons"></td>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-themes.png" alt="Theme gallery"></td>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-fonts.png" alt="Bundled monospace fonts"></td>
</tr></table>

- SwiftTerm terminal, several sessions at once; the sessions drawer lists them per server.
- Key row: esc, tab, ctrl, arrows, and **⋯** pages for symbols, PgUp/PgDn/Home/End and META; F1–F12 on the Fn row.
- Chip bar: Paste, Esc, Tab, Shift, Ctrl, Alt, Ctrl+C/D/L, plus optional Ctrl+W/U/A/E.
- Word editing presets (Natural text editing or Linux), Option as Meta per side, hardware keyboard map.
- Bundled developer fonts with ligatures and Nerd Font symbols; light/dark theme pairs, per server.

### Servers, Quick Connect and network scan

<table><tr>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-servers.png" alt="Server list with folders"></td>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-quick-login.png" alt="Quick Connect login step"></td>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-scan.gif" alt="Network scan: hosts that answer SSH, then add them"></td>
</tr></table>

- Servers in folders, each with a password or a key; import PEM, PKCS#8, PuTTY and OpenSSH keys or generate ed25519.
- Quick Connect: paste one or many hosts, pick a user from your list, a key or a password, connect, save.
- Network scan: `192.0.2.0` means the whole /24; hosts that answer SSH get a checkbox and are added in one go.
- Jump hosts: a chain of vault servers or inline `user@host:port` (ProxyJump on the desktop).
- Host keys pinned on first use; SSH agent forwarding with a per-use prompt (Allow once / this session / Deny).

### Kept sessions with rSshD

<table><tr>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-sessions.gif" alt="Sessions drawer, rsshd status chip, resume picker"></td>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-session-daemon-status.png" alt="Server daemon sheet: rsshd, tmux, screen"></td>
<td width="33%"><img src="https://radut.github.io/rsshterm/media/ios-agent-forwarding-prompt.png" alt="Agent forwarding prompt"></td>
</tr></table>

- Connect and the app checks the server: a chip says `rsshd · tmux`, or why sessions are not kept.
- Resume any kept session, all of them at once, or start a new one; per-server choice (always ask / last / new).
- Idle and hard timeouts per session; "finish work" waits for the running job before closing.
- No rSshD yet? The app offers to install it (user tarball or apt) and shows the output live.

### Files and Commander

<table><tr>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/ios-files.gif" alt="File browser and Commander"></td>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/ios-commander.png" alt="Two-pane Commander: server and S3"></td>
</tr></table>

- One `FileSource` for local files, the Files app, SFTP and S3: copy or move between any two.
- From a terminal, the folder button opens the same server's files in the shell's current folder, on the same
  connection; upload, open, share, or add a second pane.
- Commander: F3 view, F4 edit, F5 copy, F6 move, F7 mkdir, F8 delete; streaming transfers with progress and cancel.

### Vault

<table><tr>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/ios-account.png" alt="Account: vault unlocked, iCloud, master password"></td>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/mac-unlock.png" alt="macOS: unlock the vault"></td>
</tr></table>

- The vault key is wrapped once per device, once by an iCloud Keychain key, and optionally by a master password
  (scrypt). Any one of them opens it; none of them leaves your devices in the clear.
- Stored on the device and in your private iCloud database (Apple devices) or Google Drive's hidden app folder
  (every platform). Saves never overwrite another device's newer copy.

### Desktop: Linux and macOS

<img src="https://radut.github.io/rsshterm/media/linux-splits.gif" alt="Linux: splits, then one command broadcast to every pane">

<table><tr>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/linux-search.gif" alt="Linux: Ctrl+Shift+K host search opens an SSH tab"></td>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/linux-jump.gif" alt="Linux: Ctrl+1..9 and the Ctrl+Shift+J jump switcher"></td>
</tr><tr>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/mac-host-search.png" alt="macOS: host search"></td>
<td width="50%"><img src="https://radut.github.io/rsshterm/media/mac-settings.png" alt="macOS: settings"></td>
</tr></table>

- Local terminal tabs (Cmd/Ctrl+1…9), vertical and horizontal splits, zoom, equalize, broadcast input to all panes
  or a picked set; the session (tabs, splits, folders, SSH panes) comes back after a restart.
- Move tabs and panes like iTerm2 and Ghostty: drag a tab to another window or out of the window, drag a pane by
  its grip onto another pane's edge, a tab or the tab bar; Move Pane to New Tab / Window / Tab, swap, merge all
  windows, duplicate, tab colours. The shell, SSH connection or remote screen keeps running while it moves.
- Host search opens a server in a tab or a split; the jump switcher finds any open shell or starts a new one.
- The built-in SSH agent serves vault keys to every local shell, so plain `ssh web1` picks the right key.
- Touch ID on the Mac before keys are shown; Secret Service on Linux.
- Signed self-update from `latest.json` (tarball, AppImage, notarized Mac app); `.deb` installs update with apt.
- Servers, Quick Connect, network scan and files (browser and two-pane Commander), as on the phone.

### Broadcast input

Type once, run it on every server. <kbd>⌘⇧I</kbd> / <kbd>Ctrl+Shift+I</kbd> sends what you type to every pane,
<kbd>⌘⌥I</kbd> to this tab's panes, and <kbd>⌘⌥⇧I</kbd> / <kbd>Ctrl+Shift+Alt+I</kbd> opens the picker: presets (this tab,
all tabs of the window, visible panes, all windows) or the exact panes you tick, each named like its tab (title,
user@host · folder · program) and filtered on any of it. Every pane in the broadcast, the one you type in too, gets
wide deep-red stripes that run on across the dividers (as in iTerm2) and a broadcast badge, and the title says
"broadcasting input" until you stop.

<img src="https://radut.github.io/rsshterm/screens/desktop-linux/broadcast.png" alt="Linux: one command typed once runs in every pane, striped background on every pane in the broadcast">

<table><tr>
<td width="50%"><img src="https://radut.github.io/rsshterm/screens/desktop-mac/broadcast-picker.png" alt="macOS: the broadcast picker with presets and pane checkboxes"></td>
<td width="50%"><img src="https://radut.github.io/rsshterm/screens/desktop-linux/broadcast-picker.png" alt="Linux: the broadcast picker"></td>
</tr></table>

### Remote desktop

VNC and Apple Screen Sharing on Linux and macOS, RDP on Linux and macOS, tunnelled over the SSH connection you already have (or
a separate one, or direct). A server can be SSH, RDP, VNC, Apple Screen Sharing or several at once: tick them in the
server editor (Open As). VNC logs in with a VNC password, Screen Sharing with the Mac's own user and password. Opening a
server with more than one asks how to connect, one button per service; a server with one opens straight away. A
network scan adds a host that answers on 22 and 3389 as one server with both, and tells a Mac's Screen Sharing from
plain VNC on 5900 by how it greets. A screen for a host that is already saved is never merged
quietly: you are asked whether to add it to that server or keep a separate one. Saved credentials per screen, "Copy
from SSH", and a login sheet only when one is needed.

<table><tr>
<td width="50%"><img src="https://radut.github.io/rsshterm/screens/desktop-mac/remote-desktop.png" alt="macOS: a remote desktop pane"></td>
<td width="50%"><img src="https://radut.github.io/rsshterm/screens/desktop-linux/remote-desktop-rdp.png" alt="Linux: an RDP screen"></td>
</tr></table>

<table><tr>
<td width="50%"><img src="https://radut.github.io/rsshterm/screens/desktop-mac/connect-picker.png" alt="macOS: How to connect, with SSH, VNC and Screen Sharing buttons"></td>
<td width="50%"><img src="https://radut.github.io/rsshterm/screens/desktop-linux/connect-picker.png" alt="Linux: How to connect, with SSH, VNC and Screen Sharing buttons"></td>
</tr></table>

## Install

### Mac

[**Download rSshTerm for Mac**](https://github.com/radut/rsshterm/releases/download/desktop-v1.0.7/rsshterm_1.0.7_macos_universal.dmg)
(universal: Apple silicon and Intel, macOS 15+). Open the DMG and drag rSshTerm to Applications. It is signed with
Developer ID and notarized by Apple, and updates itself. Or in Terminal:

```bash
curl -fsSL https://rssh-ea902a.gitlab.io/desktop/install.sh | sh
```

### iPhone & iPad

Get rSshTerm for iPhone and iPad from the [App Store](https://apps.apple.com/app/id6838664455). Requires iOS and iPadOS 18+.

### Linux

One line on Debian/Ubuntu (adds the signed apt repo, so updates come with `apt`) or any other Linux (tarball in
`~/.local/opt`):

```bash
curl -fsSL https://rssh-ea902a.gitlab.io/desktop/install.sh | sh
```

Any distribution with glibc 2.39 or newer, as an AppImage that updates itself:

```bash
curl -fsSL https://rssh-ea902a.gitlab.io/desktop/install.sh | sh -s -- --appimage
```

Or download directly (Linux x86_64):
[.deb](https://github.com/radut/rsshterm/releases/download/desktop-v1.0.8/rsshterm_1.0.8_amd64.deb) ·
[AppImage](https://github.com/radut/rsshterm/releases/download/desktop-v1.0.8/rsshterm_1.0.8_linux_amd64.AppImage) ·
[tarball](https://github.com/radut/rsshterm/releases/download/desktop-v1.0.8/rsshterm_1.0.8_linux_amd64.tar.gz) ·
checksums [`SHA256SUMS`](https://github.com/radut/rsshterm/releases/download/desktop-v1.0.8/SHA256SUMS) ([signature](https://github.com/radut/rsshterm/releases/download/desktop-v1.0.8/SHA256SUMS.asc)).

### rSshD on your servers

Debian, Ubuntu, Raspberry Pi OS (signed apt repo plus a user service) and macOS (launchd agent):

```bash
curl -fsSLO https://rssh-ea902a.gitlab.io/install.sh && sh install.sh
```

Ubuntu 24.04 and newer, from Launchpad:

```bash
sudo add-apt-repository ppa:radut/rsshd
sudo apt install rsshd
```

`sh install.sh --uninstall` removes it; running tmux sessions are left alone. The app can also install it for you
from the Server daemon sheet.

Or download directly: .deb [x86_64](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/rsshd_1.0.1_amd64.deb) / [arm64](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/rsshd_1.0.1_arm64.deb) ·
Linux tarball [x86_64](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/rsshd_1.0.1_linux_amd64.tar.gz) / [arm64](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/rsshd_1.0.1_linux_arm64.tar.gz) ·
macOS tarball [Intel](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/rsshd_1.0.1_darwin_amd64.tar.gz) / [Apple silicon](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/rsshd_1.0.1_darwin_arm64.tar.gz) ·
checksums [`SHA256SUMS`](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/SHA256SUMS) ([signature](https://github.com/radut/rsshterm/releases/download/rsshd-v1.0.1/SHA256SUMS.asc)).

### Verify

Every release on [GitHub](https://github.com/radut/rsshterm/releases) carries versioned files, `SHA256SUMS` and its
signature (key `3C2F847F5734F445076275DD5961ADF201732BAC`, [public key](https://rssh-ea902a.gitlab.io/rssh-archive-keyring.asc)):

```bash
gpg --verify SHA256SUMS.asc SHA256SUMS && sha256sum --ignore-missing -c SHA256SUMS
```

## Keyboard

### iPhone and iPad with a hardware keyboard

Natural text editing preset (Settings › Keyboard › Word Editing); the Linux preset sends the readline keys instead.

| Keys | Does | Sends |
|---|---|---|
| ⌥ ← / ⌥ → | word left / right | `ESC b` / `ESC f` |
| ⌘ ← / ⌘ → | start / end of line | `^A` / `^E` |
| ⌥ ⌫ | delete the word before the cursor | `ESC DEL` |
| ⌘ ⌫ | delete to the start of the line | `^U` |
| fn ⌫ or ⌦ | delete the character after the cursor | `ESC [3~` |
| ⌥ ⌦ | delete the word after the cursor | `ESC d` |
| ⌘ ⌦ | delete to the end of the line | `^K` |
| ⌃ ← / ⌃ → | word left / right (where inputrc maps it) | `ESC [1;5D` / `ESC [1;5C` |
| ⌃ ⌫ | delete the word before the cursor | `^W` (or `^H`) |

Commander: <kbd>Tab</kbd> switches panes; <kbd>F3</kbd> view, <kbd>F4</kbd> edit, <kbd>F5</kbd> copy,
<kbd>F6</kbd> move, <kbd>F7</kbd> new folder, <kbd>F8</kbd> delete (also <kbd>⌘3</kbd>…<kbd>⌘8</kbd>).

### Desktop

| Action | macOS | Linux |
|---|---|---|
| New tab / window | <kbd>⌘T</kbd> / <kbd>⌘N</kbd> | <kbd>Ctrl+Shift+T</kbd> / <kbd>Ctrl+Shift+N</kbd> |
| Go to tab 1…9 | <kbd>⌘1</kbd>…<kbd>⌘9</kbd> | <kbd>Ctrl+1</kbd>…<kbd>Ctrl+9</kbd> |
| Next / previous tab | <kbd>⌘⇧]</kbd> / <kbd>⌘⇧[</kbd>, <kbd>Ctrl+Tab</kbd> | <kbd>Ctrl+PgDn</kbd> / <kbd>Ctrl+PgUp</kbd>, <kbd>Ctrl+Tab</kbd> |
| Move tab left / right | <kbd>⌘⇧←</kbd> / <kbd>⌘⇧→</kbd> | <kbd>Ctrl+Shift+PgUp</kbd> / <kbd>Ctrl+Shift+PgDn</kbd> |
| Rename tab | <kbd>⌘R</kbd> | <kbd>Ctrl+Shift+R</kbd> |
| Split right / down | <kbd>⌘D</kbd> / <kbd>⌘⇧D</kbd> | <kbd>Ctrl+Shift+E</kbd> / <kbd>Ctrl+Shift+O</kbd> |
| Focus pane | <kbd>⌘⌥←↑↓→</kbd> | <kbd>Alt+←↑↓→</kbd> |
| Next / previous pane | <kbd>⌘]</kbd> / <kbd>⌘[</kbd> | <kbd>Ctrl+Shift+]</kbd> / <kbd>Ctrl+Shift+[</kbd> |
| Resize pane | <kbd>⌘⌃←↑↓→</kbd> | <kbd>Ctrl+Shift+Alt+←↑↓→</kbd> |
| Zoom pane / equalize | <kbd>⌘⇧↩</kbd> / <kbd>⌘⌃=</kbd> | <kbd>Ctrl+Shift+X</kbd> / <kbd>Ctrl+Shift+Alt+=</kbd> |
| Close pane | <kbd>⌘W</kbd> | <kbd>Ctrl+Shift+W</kbd> |
| Host search | <kbd>⌘K</kbd> | <kbd>Ctrl+Shift+K</kbd> |
| Jump switcher | <kbd>⌘J</kbd> | <kbd>Ctrl+Shift+J</kbd> |
| Broadcast input: all panes on / off | <kbd>⌘⇧I</kbd> | <kbd>Ctrl+Shift+I</kbd> |
| Broadcast input: this tab only | <kbd>⌘⌥I</kbd> | menu |
| Broadcast picker (presets, checkboxes) | <kbd>⌘⌥⇧I</kbd> | <kbd>Ctrl+Shift+Alt+I</kbd> |
| Move pane to a new tab / new window | <kbd>⌘⌥⇧T</kbd> / <kbd>⌘⌥⇧N</kbd> | <kbd>Ctrl+Shift+Alt+T</kbd> / <kbd>Ctrl+Shift+Alt+N</kbd> |
| Move tab to a new window | <kbd>⌘⌥N</kbd> | <kbd>Ctrl+Shift+Alt+D</kbd> |
| Move pane… (pick a place: arrows + ↩, click) | <kbd>⌘⌥⇧M</kbd> | <kbd>Ctrl+Shift+Alt+M</kbd> |
| Swap pane with its neighbour | <kbd>⌘⌥⇧←↑↓→</kbd> | <kbd>Alt+Shift+←↑↓→</kbd> |
| Duplicate tab | <kbd>⌘⌥T</kbd> | menu |
| Copy / paste | <kbd>⌘C</kbd> / <kbd>⌘V</kbd> | <kbd>Ctrl+Shift+C</kbd> / <kbd>Ctrl+Shift+V</kbd> |

The bindings come from one table in the shared desktop core, so both apps stay in step.

## Privacy

rSshTerm collects no data: no account, no analytics, no crash reports, no tracking. SSH connections go straight from
your device to your servers. The vault is encrypted on the device (AES-256-GCM) before it is stored anywhere, and is
kept only on your devices, in your own private iCloud database or, if you turn it on, in your own Google Drive app
folder. The desktop apps check for updates by downloading a public, signed version file; no identifier is sent.
Details: [privacy policy](https://radut.github.io/rsshterm/privacy.html).

Every screenshot and animation here shows demo data only (example.com hosts and documentation addresses).

## FAQ

**Do I need rSshD on my servers?** No. rSshTerm is a plain SSH client without it. rSshD adds kept sessions: the
shell lives in tmux or screen on the server, so it survives the app closing or the network dropping, and you can
resume it from another device.

**Where is the vault stored, and who can open it?** On each device, sealed with AES-256-GCM, and optionally in your
private iCloud database (Apple devices) or your Google Drive app folder (every platform). Each device opens it with its
own key; iCloud Keychain or a master password lets a new device in. The developer never has access to it.

**Where do I get the iPhone and iPad app?** From the [App Store](https://apps.apple.com/app/id6838664455), free. The Mac and Linux apps are
available above.

**Which remote desktops does it open?** VNC and Apple Screen Sharing on the Mac and Linux, RDP on the Mac, Linux and
iPhone/iPad, tunnelled over the SSH connection or direct.

**Is it open source?** rSshD, the Linux app, the desktop core and the shared Swift packages are, under the Apache
License 2.0. See [Source and license](#source-and-license).

**Where do I report a problem?** On the [issue tracker](https://github.com/radut/rsshterm/issues) or the
[support page](https://radut.github.io/rsshterm/support.html).

## Source and license

rSshD, the Linux app, the desktop core and the shared Swift packages are open source under the
[Apache License 2.0](https://github.com/radut/rsshterm/blob/main/LICENSE); their source is published at
[github.com/radut/rsshterm](https://github.com/radut/rsshterm) (`rsshd/`, `desktop/`, `apple/Packages/`). The iPhone,
iPad and Mac apps from the App Store are distributed under Apple's standard licence.

rSshTerm and rSshD include open-source software, fonts and colour themes under their own licences: the list with the
full licence texts is in every app (Settings › About › Acknowledgements on iPhone and iPad, rSshTerm ›
Acknowledgements on the Mac, About › Legal on Linux), in the `THIRD_PARTY_NOTICES` file of every package and on the
[credits page](https://radut.github.io/rsshterm/credits.html).

---

Apple, iPhone, iPad, Mac, macOS, iCloud, Face ID, Touch ID and App Store are trademarks of Apple Inc., registered in
the U.S. and other countries and regions. Swift is a trademark of Apple Inc. Google Drive is a trademark of Google LLC.
Ubuntu and Launchpad are trademarks of Canonical Ltd. Linux® is the registered trademark of Linus Torvalds in the U.S.
and other countries. Raspberry Pi is a trademark of Raspberry Pi Ltd. Other names are trademarks of their respective
owners; rSshTerm is not affiliated with or endorsed by any of them.

[Privacy](https://radut.github.io/rsshterm/privacy.html) · [Support](https://radut.github.io/rsshterm/support.html) · [Credits](https://radut.github.io/rsshterm/credits.html)
