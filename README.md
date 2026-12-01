<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="Remote Control app icon">
</p>

<h1 align="center">Remote Control</h1>

<p align="center">A native remote desktop and administration app for macOS that finds the computers on your network and connects to them over VNC, Apple Remote Desktop and SSH, with a Liquid Glass design.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
    <img src="docs/screenshot-light.png" width="760" alt="Remote Control with sample Macs, Linux servers and Windows PCs in the list and the selected iMac's details in the inspector">
  </picture>
</p>

## Features

- **Network discovery:** finds Macs, Windows and Linux PCs with Screen Sharing, Apple Remote Desktop, VNC or SSH, with their hostnames, MAC addresses and operating system
- **Screen sharing** with Apple Remote Desktop sign-in (macOS user name and password) or a VNC password, in **Observe** (view only) or **Control** mode
- **Multiview:** watch many screens at once in a live grid, and double-click one to take control
- **SSH terminal** using your own `~/.ssh/config`, keys and agent
- **Run commands** on many computers at once, with optional sudo, templates, and a separate command for Windows, showing each computer's output and exit code
- **Power:** restart, shut down, sleep, lock or log out several computers at once
- **Wake-on-LAN** using the MAC addresses found while scanning
- **File transfer** between this Mac and remote computers, or from one remote computer to another, with drag and drop and **Copy to N computers**
- **Curtain mode** on Linux, and as far as Windows allows, to blank the remote screen while you work
- **Keychain:** passwords are stored per computer in your login keychain, with optional default credentials for a whole fleet
- **Updates:** checks GitHub for new releases and installs them in place after checking their signature, or skip a version
- In English, Spanish, French, German, Italian, Portuguese (Brazil), Japanese and Chinese (Simplified), following your Mac's language

## Install

Download the latest `Remote-Control-x.y.z.dmg` from [Releases](https://github.com/advandz/remote-control-app/releases), open it and drag **Remote Control** to **Applications**.

Requires macOS 26 Tahoe or later; the app runs natively on Apple silicon and Intel. It isn't notarized, so if macOS can't verify it, choose **Open Anyway** in **System Settings → Privacy & Security**.

The first time you scan, allow Remote Control to find devices on your local network. Without that, macOS hides other computers from it.

## macOS Gatekeeper

Remote Control isn't notarized by Apple, so macOS Gatekeeper may stop it the first time you open it. You may see a message such as:

- “Remote Control” is damaged and can't be opened. You should move it to the Trash.
- “Remote Control” can't be opened because Apple cannot check it for malicious software.
- “Remote Control” is not safe to open.

The download isn't corrupt. macOS marks every app downloaded from the internet as quarantined, and Gatekeeper blocks quarantined apps that aren't notarized.

**To open it**

1. Drag **Remote Control** to **Applications**, then open it. When macOS blocks it, click **Done** (not **Move to Trash**).
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to the message about Remote Control, click **Open Anyway**, then confirm with your password or Touch ID.

**If it says the app is damaged**

That message has no **Open Anyway** button. Remove the quarantine flag in Terminal, then open the app normally:

```bash
xattr -dr com.apple.quarantine "/Applications/Remote Control.app"
```

If the app isn't in **Applications**, use its actual path. Only do this for a copy you downloaded from this repository's [Releases](https://github.com/advandz/remote-control-app/releases) page.

## Set up the computers you manage

| Computer | Screen sharing | SSH (terminal, commands, power, files, curtain) |
|:--|:--|:--|
| **Mac** | **System Settings → General → Sharing → Screen Sharing** (or **Remote Management**) | **Remote Login** in the same place |
| **Linux** | A VNC server such as x11vnc or TigerVNC, with VNC password authentication | `openssh-server`. Curtain mode also needs an X11 session with `xset` and `xinput` |
| **Windows** | A VNC server such as TightVNC, UltraVNC or RealVNC, with VNC password authentication | The **OpenSSH Server** optional feature |

## Use

- **Scan the network:** the toolbar's scan button or **File → Scan Network** (⇧⌘R). **File → Refresh Status** (⌥⌘R) only checks which known computers are online.
- **Add a computer** that isn't found automatically with **+**, by address or hostname. **Detect** checks which services it offers.
- **Connect:** double-click a computer to control its screen, or open an SSH terminal if it has no screen sharing. The toolbar and the right-click menu have **Observe**, **Control**, **Multiview**, **Terminal**, **Run Command**, **Copy Files**, **Wake** and **Power**, and they work on every selected computer.
- **Credentials:** set them in the inspector (the toolbar's sidebar button), or enter them when you connect and choose **Remember in Keychain**. Default credentials for every computer are in **Settings → Credentials**.
- **In a screen sharing window:** switch between **Observe** and **Control**, send the clipboard either way, type text, send Ctrl‑Alt‑Delete, take a screenshot or turn curtain mode on.
- **Settings:** **Remote Control → Settings…** (⌘,) for scan ranges and ports, screen sharing options, SSH host key checking and default credentials.

## Build from source

You need Xcode 26, which compiles the Liquid Glass icon and the translations. Select it once:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
xcodebuild -runFirstLaunch
```

Then build:

| Command | What it does |
|:--|:--|
| `./build-app.sh` | Builds the universal, ad-hoc signed app into `build/Remote Control.app`, and `build/Remote-Control-<version>.dmg` |
| `./build-app.sh release --open` | Also opens it |
| `swift test` | Runs the encryption, protocol, network-parsing and update-signature tests, including a fake VNC server |
| `./Scripts/update-strings.sh` | Adds new text from the code to `Resources/Localizable.xcstrings` and lists anything untranslated |
| `./Scripts/check-strings.py` | Checks that every string is translated and keeps its placeholders |
| `swift Scripts/sign-update.swift sign <dmg> <version>` | Signs a disk image for the updater (`build-app.sh` does this when the key exists) |
| `./Scripts/make-icon.sh` | Re-renders the README icon and previews of each appearance from `Resources/AppIcon.icon` |

Run the built **.app**, not the bare binary from `swift build`: macOS only gives Local Network access, which scanning needs, to an app bundle. The package opens in Xcode too (`open Package.swift`). SwiftTerm, for the terminal, is the only dependency, and SwiftPM fetches it.

Translations live in `Resources/Localizable.xcstrings`; edit them in Xcode's String Catalog editor or in the JSON. To add a language, translate every key into it and the build picks it up.

The icon is an Icon Composer document, `Resources/AppIcon.icon`, with light, dark, clear and tinted appearances. Open it in Icon Composer to adjust it.

## Release

Updates are signed: the app only installs a disk image whose signature matches the public key built into it (`Sources/RemoteApp/Services/UpdateSigning.swift`), so a forged or tampered download is rejected. The signed message includes the version, so an older image can't be passed off as a newer release.

1. One time: `swift Scripts/sign-update.swift keygen` creates the private key in `~/.com.advandz.remotecontrol/` (outside this repository) and prints the public key to put in `UpdateSigning.swift`. Back the key up and never commit it. Losing it means existing installs can't be updated automatically.
2. Set the version (`CFBundleShortVersionString` and `CFBundleVersion`) in `Resources/Info.plist`.
3. Run `./build-app.sh`. It builds the app and DMG and signs the DMG, writing `build/Remote-Control-<version>.dmg.sig`.
4. Commit, then tag and publish the release, attaching **both** files:

   ```bash
   git tag v1.0.1 && git push origin v1.0.1
   gh release create v1.0.1 build/Remote-Control-1.0.1.dmg build/Remote-Control-1.0.1.dmg.sig --title "Remote Control 1.0.1" --notes "What changed"
   ```

The app checks the newest version tag shortly after launch and once a day, or from **Remote Control → Check for Updates…**, and offers to install the DMG attached to its release. The release notes are shown in the prompt. A release without the `.sig` file isn't installed automatically; the app sends people to the release page instead. Updating in place needs the app in a folder you can write to, such as **Applications**.

## Command line

`--demo` opens the window with only made-up sample computers, as in the screenshot above. It doesn't scan, probe, save or check for updates. Add `--light` or `--dark` to pick the appearance:

```bash
open "build/Remote Control.app" --args --demo --dark
```

To try another language once:

```bash
open "build/Remote Control.app" --args -AppleLanguages '(de)'
```

To test the updater against your own feed instead of GitHub (it must serve the same API paths, and allows plain HTTP only from this Mac):

```bash
open --env REMOTE_CONTROL_UPDATE_FEED=http://127.0.0.1:8765 "build/Remote Control.app"
```

To check that SSH can read passwords from the Keychain (it saves, reads back and deletes a test item):

```bash
"build/Remote Control.app/Contents/MacOS/RemoteControl" --keychain-selftest
```

## How it works

| Part | How |
|:--|:--|
| **Discovery** | The subnets of the active network interfaces (each up to a /22), or your own ranges such as `10.0.0.0/24, 10.0.1.5-40`. It probes ports 22, 5900, 5901, 3283, 3389, 445 and 548, reads the SSH and VNC greetings, looks up names through DNS, multicast DNS and Bonjour, and reads MAC addresses from the ARP table. The operating system is guessed from Apple's VNC greeting, the SSH banner and the open ports. |
| **Screen sharing** | A built-in VNC (RFB) client for versions 3.3, 3.7 and 3.8 and Apple's 3.889. Sign-in: Apple Remote Desktop (Diffie-Hellman and AES-128), VNC password, or none. Encodings: ZRLE, Hextile, RRE, CopyRect and Raw, plus desktop resizing. |
| **SSH** | The system's `/usr/bin/ssh` and `sftp`. Passwords come from the Keychain through an askpass helper (the app itself), so they never appear in command lines, the environment or files. Host keys that change are always refused. |
| **Wake-on-LAN** | A magic packet on UDP ports 9 and 7 to the broadcast address of every local network. |
| **Curtain mode** | **Linux:** turns the display off and disables local keyboards and mice, keeping the virtual input VNC uses. **Windows:** turns the monitor off, but local input can wake it. **macOS:** not available, because Apple's curtain mode is a private Remote Desktop feature. |

## Good to know

- Sign-in methods other than Apple Remote Desktop, VNC password and none aren't supported yet, for example VeNCrypt/TLS (some TigerVNC setups) or RealVNC's RA2. The error message names the method the server asked for.
- Tight and JPEG encodings aren't supported, so the server sends ZRLE or Hextile instead, and clipboard text is limited to Latin-1.
- Apple's options to log in as another user or use a virtual display aren't supported.
- The app isn't sandboxed, because it runs `ssh` and `sftp` and sends broadcast packets for Wake-on-LAN.
- Computers you've found or saved are kept in `~/Library/Application Support/Remote Control`, and passwords only in your login keychain. Nothing leaves your Mac except the connections you make and the update check, which asks GitHub for the repository's tags.
- So far it has been tested against macOS Screen Sharing. Windows and Linux computers haven't been tested yet.

## License

Copyright © 2026 Advandz Technologies, LLC. Released under the [MIT License](LICENSE).
