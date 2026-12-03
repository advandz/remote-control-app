# Remote Control for developers

How to build, test, translate and release Remote Control. To install and use the app, see the [README](README.md).

## Requirements

- macOS 26 Tahoe or later
- Xcode 26, which compiles the Liquid Glass icon and the translations

## Project layout

| Path | Contents |
|:--|:--|
| `Sources/RemoteApp/App` | App entry point, windows, menu commands and the SSH askpass entry |
| `Sources/RemoteApp/Models` | Computers, settings, batch runs and demo data |
| `Sources/RemoteApp/Services` | Network scanning, Bonjour, Keychain, Wake-on-LAN, curtain mode and the updater |
| `Sources/RemoteApp/SSH` | SSH sessions, askpass helper and SFTP file transfer |
| `Sources/RemoteApp/VNC` | The VNC (RFB) client: connection, sign-in crypto, decoders and the screen view |
| `Sources/RemoteApp/Views` | SwiftUI windows, inspector and settings sheet |
| `Tests/RemoteAppTests` | Crypto, protocol (with a fake VNC server) and updater tests |
| `Resources` | Info.plist, String Catalogs, the Icon Composer icon and the README icon |
| `Scripts` | Translation, icon and update-signing tools |

## Build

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
2. Set the version (`CFBundleShortVersionString` and `CFBundleVersion`) in `Resources/Info.plist`. Edit the file directly: `PlistBuddy` and `plutil` rewrite it and drop the copyright comment.
3. Run `./build-app.sh`. It builds the app and DMG and signs the DMG, writing `build/Remote-Control-<version>.dmg.sig`.
4. Commit, then tag and publish the release, attaching **both** files:

   ```bash
   git tag v1.0.1 && git push origin v1.0.1
   gh release create v1.0.1 build/Remote-Control-1.0.1.dmg build/Remote-Control-1.0.1.dmg.sig --title "Remote Control 1.0.1" --notes "What changed"
   ```

The app checks the newest version tag shortly after launch and once a day, or from **Remote Control → Check for Updates…**, and offers to install the DMG attached to its release. The release notes are shown in the prompt. A release without the `.sig` file isn't installed automatically; the app sends people to the release page instead. Updating in place needs the app in a folder you can write to, such as **Applications**.

## Command line

`--demo` opens the window with only made-up sample computers, as in the README screenshots. It doesn't scan, probe, save or check for updates. Add `--light` or `--dark` to pick the appearance:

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

## Known limitations

- Sign-in methods other than Apple Remote Desktop, VNC password and none aren't supported yet, for example VeNCrypt/TLS (some TigerVNC setups) or RealVNC's RA2. The error message names the method the server asked for.
- Tight and JPEG encodings aren't supported, so the server sends ZRLE or Hextile instead, and clipboard text is limited to Latin-1.
- Apple's options to log in as another user or use a virtual display aren't supported.
- The app isn't sandboxed, because it runs `ssh` and `sftp` and sends broadcast packets for Wake-on-LAN.
- Computers are saved in `~/Library/Application Support/Remote Control` and passwords only in the login keychain. The only connections the app makes on its own are the network scan and the update check, which asks GitHub for the repository's tags.
- Tested against macOS Screen Sharing; Windows and Linux computers haven't been tested yet.

## License

Copyright © 2026 Advandz Technologies, LLC. Released under the [MIT License](LICENSE).
