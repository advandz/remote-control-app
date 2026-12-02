<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="Remote Control app icon">
</p>

<h1 align="center">Remote Control</h1>

<p align="center">See, control and manage the Macs, Windows PCs and Linux computers on your network from one app.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
    <img src="docs/screenshot-light.png" width="760" alt="Remote Control with sample Macs, Linux servers and Windows PCs in the list and the selected iMac's details in the inspector">
  </picture>
</p>

## Features

- **Finds your computers:** scans your network for Macs, Windows PCs and Linux computers you can connect to
- **Screen sharing:** watch a screen, or take control of it with your keyboard and mouse
- **Multiview:** watch many screens at once, and double-click one to take control
- **Terminal:** open a command line on a remote computer
- **Run commands** on many computers at once and see each one's result
- **Power:** restart, shut down, sleep, lock or log out several computers at once
- **Wake-on-LAN:** turn on sleeping computers over the network
- **File transfer:** drag files between your Mac and other computers, or copy them to many computers at once
- **Curtain mode:** blank a Linux or Windows computer's screen while you work on it
- **Passwords stay safe** in your Mac's keychain
- **Updates itself** when a new version comes out
- In English, Spanish, French, German, Italian, Portuguese, Japanese and Chinese

## Install

1. Download the latest **Remote-Control-x.y.z.dmg** from [Releases](https://github.com/advandz/remote-control-app/releases).
2. Open it and drag **Remote Control** onto **Applications**.
3. Open **Remote Control** from your Applications folder. If macOS won't open it, see [macOS Gatekeeper](#macos-gatekeeper) below.
4. The first time you scan, macOS asks whether Remote Control may find devices on your local network. Click **Allow**, or it can't see other computers.

You need macOS 26 Tahoe or later, on an Apple silicon or Intel Mac.

## macOS Gatekeeper

Remote Control isn't notarized by Apple, so macOS may stop it the first time you open it, with a message such as:

- “Remote Control” is damaged and can't be opened. You should move it to the Trash.
- “Remote Control” can't be opened because Apple cannot check it for malicious software.
- “Remote Control” is not safe to open.

The download isn't damaged. macOS shows this for apps from the internet that Apple hasn't checked.

**To open it**

1. When macOS blocks the app, click **Done** (not **Move to Trash**).
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to the message about Remote Control, click **Open Anyway**, then enter your password or use Touch ID.

**If it says the app is damaged**

That message has no **Open Anyway** button. Open the **Terminal** app (in Applications → Utilities), paste this line, press Return, then open Remote Control again:

```bash
xattr -dr com.apple.quarantine "/Applications/Remote Control.app"
```

Only do this for a copy you downloaded from this page's [Releases](https://github.com/advandz/remote-control-app/releases).

## Set up the computers you manage

Turn these on, on each computer you want to reach:

| Computer | To see and control the screen | For terminal, commands, power, files and curtain mode |
|:--|:--|:--|
| **Mac** | **System Settings → General → Sharing → Screen Sharing** (or **Remote Management**) | **Remote Login**, in the same place |
| **Windows** | Install a VNC server such as TightVNC, UltraVNC or RealVNC and set a VNC password | Turn on the **OpenSSH Server** optional feature |
| **Linux** | Install a VNC server such as x11vnc or TigerVNC and set a VNC password | Install **openssh-server** |

## Use

- **Find computers:** click the scan button in the toolbar, or choose **File → Scan Network**.
- **Add a computer by hand:** click **+** and type its address or name.
- **Connect:** double-click a computer to control its screen. Select one or more computers to watch, control, open a terminal, run a command, copy files, wake them or turn them off from the toolbar or by right-clicking.
- **Passwords:** for a Mac, use an account name and password on that Mac; for other computers, the VNC password. Type them when you connect and choose **Remember in Keychain**, or set them in the inspector (the toolbar's sidebar button).
- **While controlling a screen:** switch between watching and controlling, share the clipboard, type text, send Ctrl‑Alt‑Delete, take a screenshot or turn on curtain mode from the window's toolbar.
- **Settings:** choose **Remote Control → Settings…** to change which networks are scanned, screen sharing options and default passwords for all computers.
- **Updates:** Remote Control tells you when a new version is available. You can also choose **Remote Control → Check for Updates…**.

Want to build it yourself or contribute? See [DEVELOPER.md](DEVELOPER.md).

## License

Copyright © 2026 Advandz Technologies, LLC. Released under the [MIT License](LICENSE).
